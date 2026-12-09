require "digest"
require "stringio"

module Addons
  # The one generic write path for addon output (docs/invariants/addons.md). An addon hands over a
  # set of files of any type; each is written into the library through the port and tied to
  # `state` as an AddonFile with its role. Never inspects the bytes. Backend-neutral:
  #   - share/s3 (port_writable): FileLayer#write.
  #   - chunk_remote: a single-chunk begin_upload/put_chunk/finalize_upload, the web uploader's
  #     two-phase commit driven server-side. The bytes are generated here, so there is no client to
  #     presign for (§15 is about client uploads). See #write_chunk.
  # Writes to `parent_node_id` (default: root) with the caller's names and creates; a file may
  # override its destination and ask to replace what is at its name (see #write).
  module LibraryOutput
    module_function

    # files: [{ name:, bytes:, content_type:, role:, parent_node_id?, replace? }].
    # Returns this save's AddonFiles, created or updated in place (see #upsert_file!).
    #
    # Two per-file options, both defaulting to the plain behaviour:
    #
    #   parent_node_id — this file's own destination, overriding the call's, because one save can
    #                    collide on some outputs and not others. `fetch` rather than `||`, so an
    #                    explicit `parent_node_id: nil` (the library root) is honoured.
    #   replace        — rewrite the file already at that name, keeping its node: node_id survival
    #                    is the whole point (attachments, links and tags are keyed on it).
    #
    # Which folder a name belongs in is project policy (Project::Folders), decided by the door. This
    # class never inspects the bytes and must not start inspecting the names either.
    def write(user:, state:, parent_node_id:, files:)
      files.each_with_index.map do |f, i|
        dest = f.fetch(:parent_node_id, parent_node_id)
        replace = f[:replace].present?
        node_id = write_bytes!(user, parent_node_id: dest, name: f[:name], bytes: f[:bytes], replace:)
        enqueue_preview(user, node_id, f[:name])
        upsert_file!(state, node_id:, role: f[:role], content_type: f[:content_type], position: i)
      end
    end

    # The one port_writable? branch (CLAUDE.md §14d keeps the count at one), callable by a non-addon
    # door. An addon save and an editor save are the same operation: server-side bytes into a
    # library file, replacing what is there, reusing the node. An addon save also records an
    # addon_files row. Named `write_bytes!` so this class does not have two different `write`s. The
    # second caller is recorded in docs/invariants/addons.md rather than moving this class.
    #
    # `expect_token:` is what the caller believes the store holds, compared by the adapter against
    # the store rather than the catalog. nil means no check, which every addon save passes;
    # Node::TextSave opts in.
    #
    # Only the port_writable branch takes it. chunk_remote already has a stronger check: it commits
    # with `base_version_id`, and the sync server turns a stale base into a recorded conflict, never
    # a lost edit (§6). A token keyed on the lagging mirror would be a second, weaker guard.
    def write_bytes!(user, parent_node_id:, name:, bytes:, replace: false, expect_token: nil)
      f = { name:, bytes: }
      caps = FileLayer.current.capabilities
      return write_chunk(user, parent_node_id, f, replace) unless caps.port_writable?

      write_port(user, parent_node_id, f, replace, expect_token)
    end

    # Upsert, not create, because a replace keeps the node: `addon_files` is unique on
    # [addon_state_id, node_id], so a revision that rewrites the same node would otherwise raise
    # RecordNotUnique.
    #
    # A row whose file the bundle stopped emitting is left alone, deliberately: that file is still a
    # library file the user may have renamed or attached, and the row is the only record that this
    # state produced it (§14c).
    #
    # So `position` is only unique within one save, and `revision` says which save. Every row this
    # save touches is stamped with `state.revision` (already bumped by the door), the update as much
    # as the create; a state's current outputs are its rows at its highest revision.
    def upsert_file!(state, node_id:, role:, content_type:, position:)
      row = state.files.find_or_initialize_by(node_id:)
      row.update!(role:, content_type:, position:, revision: state.revision)
      row
    end

    # The live file already at (parent, name), or nil: what a replace rewrites. Used by the
    # chunk_remote branch only. The port resolves a replace by `storage_path`; this one resolves by
    # (parent, name), because chunk_remote nodes have no `storage_path`. Keep the two separate
    # (CLAUDE.md §14a).
    #
    # `kind: "file"` is load-bearing: without it a directory at that name would be reused as this
    # save's node_id, and the sync server refuses to turn a directory into a file (409, which
    # Transport#interpret raises as FileLayer::UnsupportedOperation), so the save would be refused.
    # A regression test pins it.
    def existing_at(user, parent_node_id, name)
      user.nodes.present.find_by(parent_node_id:, name:, kind: "file")
    end

    # --- share / s3 -----------------------------------------------------------
    def write_port(user, parent_node_id, f, replace = false, expect_token = nil)
      info = FileLayer.current.write(user, parent_node_id:, name: f[:name],
                                     io: StringIO.new(f[:bytes].b), replace:, expect_token:)
      info.node_id
    end

    # --- chunk_remote: single-chunk two-phase commit, driven server-side ------------
    #
    # A replace here is just a new version: commit against the existing node_id with its current
    # version as `base_version_id`. A current base is a clean fast-forward and a stale one becomes a
    # recorded conflict, never a silent drop (§6), and the old bytes stay restorable.
    #
    # The bytes go through `#put_chunk`, a port verb, never a direct chunk-store call (that is a
    # NameError without the sync engine in-process; architecture_invariants_test.rb pins zero such
    # references). It is its own verb rather than a parameter on `#begin_upload`, which hands back
    # presigned URLs and never touches a byte; that is what keeps §15 true for browser uploads, and
    # one method with two contracts chosen by caller would break it. Only the adapter knows how to
    # put a chunk without a loopback into this Puma pool (§14e), so the caller must not decide.
    def write_chunk(user, parent_node_id, f, replace = false)
      bytes = f[:bytes].b
      existing = (existing_at(user, parent_node_id, f[:name]) if replace)
      hash = Digest::SHA256.hexdigest(bytes)
      manifest = [ { hash:, offset: 0, length: bytes.bytesize } ]
      begun = FileLayer.current.begin_upload(
        user, name: f[:name], parent_node_id:,
        node_id: existing&.node_id, base_version_id: existing&.current_version_id,
        size: bytes.bytesize, mtime: (Time.current.to_f * 1e9).to_i, manifest:
      )
      begun.missing.each { |h| FileLayer.current.put_chunk(user, begun:, hash: h, bytes:) }
      # verify: false: the bytes were written synchronously just above, so re-verifying would be a
      # wasted storage round trip. No `broadcast:` keyword: the sync server nudges the user's
      # devices on every finalize (CLAUDE.md §14a).
      FileLayer.current.finalize_upload(user, commit_id: begun.commit_id, verify: false)
      begun.node_id
    end

    # The one stat-then-enqueue for a file whose bytes just landed in the library, however they got
    # there (this module's writes, a share/s3 upload through the port, or a browser PUT finalized on
    # chunk_remote). It asks the port for the node's content token, so it never needs to know which.
    # Returns that token (nil when nothing was enqueued) so a caller such as Node::TextSave takes it
    # from the same stat rather than keeping its own copy. Best-effort: a vanished or unmounted
    # library answers nil, because a preview is not part of the write's success.
    def enqueue_preview(user, node_id, name)
      info = FileLayer.current.stat(user, node_id:)
      return unless info&.content_token

      Previews::Enqueue.call(user:, node_id:, name:, version_id: info.content_token)
      info.content_token
    rescue FileLayer::NotFound, FileLayer::FetchError
      nil
    end
  end
end
