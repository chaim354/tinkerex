module Files
  # The two-phase presigned upload (chunk_remote): `create` begins a commit, `update` finalizes it.
  # The share/s3 door, one multipart POST, is FilesController#create, whose header argues the two flows.
  class UploadsController < ApplicationController
    include FileLayerRescues
    # The same intake sweep and sentence FilesController#create uses.
    include ProjectFolderIntake
    include DemoUploadCap

    # Gated on `syncable`, not on `!port_writable` (§14a).
    require_capability! :syncable, only: %i[create update],
                                   hint: "Upload through POST /files, which writes to this " \
                                         "deployment's library backend directly."

    # The shared demo's per-file cap, after the capability gate and before the port is touched.
    before_action :refuse_oversized_demo_upload!, only: :create

    # POST /files/begin_upload (JSON)
    #   { name, size, parent_node_id?, manifest: [{hash, offset, length}, ...] }
    # -> { commit_id, node_id, put_urls: { hash => url }, missing }
    # The port records the pending commit and presigns only the missing chunks.
    def create
      name = params.require(:name)
      # Both halves of the leaf-name door check (§14b), here at `begin` because this is where a name
      # enters (finalize sees only a commit_id), and before any pending commit is written. The sync
      # server validates the manifest, not the name, so without this a node named "../../escape.txt"
      # reaches every device's mount; this door is chunk-only, so no share/s3 leg would notice.
      #
      # It stays at the door, not in the port: the door is the layer that knows a name is being
      # minted, and a per-adapter copy is the "guard on two backends, missing on the third" shape
      # §14b warns against.
      unless Node.valid_leaf_name?(name) && !Library::ReservedNames.reserved?(name)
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
      # No per-action UnsupportedOperation rescue: a malformed manifest raises it, and the
      # class-level rescue_from (FileLayerRescues) already answers 422 with its message.
    end

    # POST /files/finalize_upload (JSON) { commit_id }
    # `verify: true` confirms the bytes landed in storage before the version is recorded.
    #
    # The device nudge is the sync server's, on every finalize, so there is nothing to do here (§14a).
    def update
      result = FileLayer.current.finalize_upload(
        current_user, commit_id: params.require(:commit_id), verify: true
      )
      # The same `notice` sentence as FilesController#create: Save-to-library reads it off both
      # doors, and one wording is what stops the two from drifting.
      notice = nil
      if result.info
        # The one stat-then-enqueue, shared with FilesController#create's path.
        Addons::LibraryOutput.enqueue_preview(current_user, result.info.node_id, result.info.name)
        notice = project_intake_notice(intake_project_folder(result.info.node_id), result.info.name)
      end
      render json: { version_id: result.version_id, seq: result.seq, notice: }
    rescue FileLayer::ChunksMissing => e
      render json: { error: "chunks_missing", missing: e.hashes }, status: :unprocessable_entity
    end
  end
end
