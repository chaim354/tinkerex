module Files
  # THE TWO-PHASE PRESIGNED UPLOAD (chunk_remote): `create` begins a commit and `update` finalizes
  # it. Split out of FilesController's `begin_upload` and `finalize_upload` actions (2026-12-09); the
  # routes (POST /files/begin_upload, POST /files/finalize_upload), helpers and wire are unchanged.
  # The share/s3 door, one multipart POST, is still FilesController#create; FilesController's header
  # argues the two flows and why each refusal is honest.
  class UploadsController < ApplicationController
    include FileLayerRescues
    # #intake_project_folder and #project_intake_notice, the same sweep and sentence FilesController#create uses.
    include ProjectFolderIntake
    include DemoUploadCap

    # Gated on `syncable`, not on `!port_writable` — FilesController's "THE UPLOAD BRANCH" says why.
    require_capability! :syncable, only: %i[create update],
                                   hint: "Upload through POST /files, which writes to this " \
                                         "deployment's library backend directly."

    # THE SHARED DEMO'S PER-FILE CAP (DemoUploadCap), after the capability gate above and before the
    # door touches the port.
    before_action :refuse_oversized_demo_upload!, only: :create

    # --- Upload: phase 1 (begin) -------------------------------------------------
    # POST /files/begin_upload (JSON)
    #   { name, size, parent_node_id?, manifest: [{hash, offset, length}, ...] }
    # -> { commit_id, node_id, put_urls: { hash => url }, missing }
    # Calls FileLayer#begin_upload (Task 8): records the pending commit + presigns ONLY missing
    # chunks. This controller no longer names Sync::Commit at all -- the port wraps it.
    def create
      name = params.require(:name)
      # THE NAME CHECK THIS DOOR NEVER HAD — both halves of it, and it was the WEAKEST of the three
      # web doors that mint a name rather than the strongest. `name` went straight to
      # Sync::Commit.begin, which validates the MANIFEST exhaustively and the name not at all, and
      # Node validates `name` for presence only. Probed through the real two-phase flow: begin=200,
      # finalize=200, and a live node called "../../escape.txt" in the changelog, bound for every
      # device's real mount — the exact defect §14c records as closed at the addon door, still open
      # here. `.DS_Store` / `.trash` / `.maker-tmp-x` went the same way.
      #
      # THIS DOOR IS CHUNK-ONLY (`syncable`-gated), which is why nothing cross-backend could catch
      # it: there is no share/s3 leg whose port `leaf!`/`observable!` would have refused these and
      # made the divergence visible. The one guard is the one written here.
      #
      # AT `begin`, NOT `finalize`, because this is where a name enters the system — #update (finalize)
      # is handed a commit_id and never sees a name. Refusing before FileLayer#begin_upload also
      # means no PendingCommit row is written for a name that can never become a legal node.
      #
      # STAYS AT THIS DOOR, NOT MOVED INTO THE PORT (Task 8's own design question, argued rather than
      # assumed): CLAUDE.md §14c's recorded failure shape is exactly "a guard that exists on two
      # backends and silently does not on the third", born from re-implementing one check PER
      # ADAPTER. Share and S3 already validate names inside their OWN `leaf!`; a THIRD, independent
      # copy inside Chunk#begin_upload would be that failure shape again, not a fix for it — the
      # actual fix (2026-08-10) was making every web door that MINTS a name call this SAME shared
      # pairing before choosing a backend at all, which is what already happens here. Moving it into
      # the port would also strand it: LibraryOutput's own save door (Tools::AddonsController#
      # parse_files) already runs the identical pairing before EVER reaching FileLayer, so a copy
      # inside Chunk#begin_upload would run a second time for that caller and never for this one
      # gaining anything — the door is the layer that knows a name is about to be minted; the port
      # does not.
      #
      # Same pairing as Tools::AddonsController#parse_files and LibraryFoldersController#create:
      # syntax first, then the library's own reserved namespace. See Library::ReservedNames.
      unless Maker::MoveNode.valid_leaf_name?(name) && !Library::ReservedNames.reserved?(name)
        return render json: { error: "#{name.inspect} is not a valid file name" },
                      status: :unprocessable_entity
      end
      manifest = (params[:manifest] || []).map { |c| c.permit(:hash, :offset, :length).to_h }

      result = FileLayer.current.begin_upload(
        current_user, name:, parent_node_id: params[:parent_node_id],
        size: params.require(:size).to_i, mtime: (Time.current.to_f * 1e9).to_i, manifest:
      )

      render json: {
        commit_id: result.commit_id, node_id: result.node_id,
        put_urls: result.put_urls, missing: result.missing
      }
      # No `rescue FileLayer::UnsupportedOperation` here -- a malformed manifest raises it now
      # (Chunk#begin_upload re-raises Sync::Commit::InvalidManifest as this), and the controller's
      # own class-level `rescue_from FileLayer::UnsupportedOperation` (FileLayerRescues) already renders
      # `{ error: e.message }` at 422, byte-identical to what this action's old per-action rescue
      # produced. A second, redundant rescue here would only ever shadow that one.
    end

    # --- Upload: phase 2 (finalize) ---------------------------------------------
    # POST /files/finalize_upload (JSON) { commit_id }
    # Calls FileLayer#finalize_upload (Task 8; verify: true — confirm the bytes actually landed in
    # storage before creating the immutable version + changelog entry).
    #
    # THE NUDGE IS THE SYNC SERVER'S, not this action's and not the port's: it tells the user's
    # devices on every finalize, so no caller can forget one (§14a). Nothing to do here.
    def update
      result = FileLayer.current.finalize_upload(
        current_user, commit_id: params.require(:commit_id), verify: true
      )
      # THE SAME SENTENCE AS FilesController#create's, FOR THE SAME REASON AND SINCE THE SAME SLICE (stage 4, S4-3).
      # This comment previously recorded that the fact was deliberately not surfaced because
      # `uploadChunkFile` "never reads a single key from its response body" — true then, false now:
      # Save-to-library reads `notice` off both doors, and lib/chunk_upload.js returns it from both,
      # so a chunk_remote maker gets the same feedback a share maker gets. Two doors, one wording,
      # which is what stops them drifting (§14a's one-condition-two-answers).
      notice = nil
      if result.info
        # The ONE stat-then-enqueue, the same one UploadBatch calls for FilesController#create (F-S21-2).
        Maker::Addons::LibraryOutput.enqueue_preview(current_user, result.info.node_id, result.info.name)
        notice = project_intake_notice(intake_project_folder(result.info.node_id), result.info.name)
      end
      render json: { version_id: result.version_id, seq: result.seq, notice: }
    rescue FileLayer::ChunksMissing => e
      render json: { error: "chunks_missing", missing: e.hashes }, status: :unprocessable_entity
    end
  end
end
