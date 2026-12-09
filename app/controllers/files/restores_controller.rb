module Files
  # Put a file's old version back as a pending edit.
  class RestoresController < ApplicationController
    include FileLayerRescues
    include FileHistory
    # EDITABLE_MAX_BYTES and #render_save_error, the editor Save's own.
    include FileEditing

    # POST /files/:id/restore/:oid. It does not commit: the maker reviews it in the commit box like
    # any other change, so an accidental restore is one click from undone.
    def create
      node, root = repo_context!
      return render_save_error(:unprocessable_entity, "Only files inside a git repository can be restored.") if root.nil?

      # Gated on local_worktree? even though the port writes on every backend: a restore is undone by
      # committing or reverting, neither possible where the repository is not on this box.
      # chunk_remote mirrors a repository's `.git` into the catalog (§14b), so that state is real.
      # Git::History.new dereferences `local.rugged`, so the refusal check must stay before it.
      unless FileLayer.current.capabilities.local_worktree?
        return render_save_error(:unprocessable_entity, "Restoring needs a library on a local filesystem.")
      end

      local = Git::LocalRepo.open(current_user, root)
      return render_save_error(:unprocessable_entity, local.refusal) if local.refusal

      rel = repo_relative_path(node, root)
      content = rel && Git::History.new(local).blob_at(params[:oid], rel)
      return head :not_found if content.nil?

      if content.bytesize > EDITABLE_MAX_BYTES
        return render_save_error(:unprocessable_entity, "That version is too large to restore here.")
      end
      # A no-op restore is refused: identical bytes make a pending edit the commit box drops at once
      # as unchanged, so the button would appear broken.
      if content == FileLayer.current.read(current_user, node_id: node.node_id)
        return render_save_error(:unprocessable_entity, "That version is already what is on disk.")
      end

      # The editor Save's door, with `replace: true`, which reuses the node. A delete-then-create
      # would orphan every attachment, BOM line and tag pointing at it (§14a).
      Addons::LibraryOutput.write_bytes!(current_user, parent_node_id: node.parent_node_id,
                                                name: node.name, bytes: content, replace: true)
      RepoEdit.record!(user: current_user, repo_root_node_id: root.node_id, node_id: node.node_id)
      redirect_to file_path(node.node_id), notice: "Restored #{node.name}. Review it in the commit box."
    rescue FileLayer::FetchError
      render_save_error(:service_unavailable, UNREACHABLE)
    end
  end
end
