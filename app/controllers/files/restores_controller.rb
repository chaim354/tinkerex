module Files
  # PUT A FILE'S OLD VERSION BACK AS A PENDING EDIT, split out of FilesController's `restore` action
  # (2026-12-09); the route, helper and answers are unchanged.
  class RestoresController < ApplicationController
    include FileLayerRescues
    include FileHistory
    # EDITABLE_MAX_BYTES and #render_save_error, the editor's Save's own (FilesController#update).
    include FileEditing

    # POST /files/:id/restore/:oid — put an old version back as a PENDING EDIT. It does not commit;
    # the maker reviews it in the commit box like any other change (spec part 6), which is what makes
    # an accidental restore one click from undone rather than a second commit to write.
    def create
      node, root = repo_context!
      return render_save_error(:unprocessable_entity, "Only files inside a git repository can be restored.") if root.nil?

      # GATED ON local_worktree? EVEN THOUGH THE PORT WRITES ON EVERY BACKEND. A restore is undone by
      # committing or reverting it, and neither is possible where the repository is not on this box --
      # so a restore the maker cannot then commit is a trap, not a feature. chunk_remote MIRRORS a
      # repository's `.git` directory into the catalog (§14b), so this is a state a real deployment
      # reaches, not a hypothetical.
      #
      # IT IS NOT THE LINE THAT KEEPS THIS OFF `FileLayer::Share#absolute_path` -- probed, not
      # assumed: `LocalRepo#refusal` below asks the same capability FIRST and returns before touching
      # `workdir`, so deleting this block answers 422 either way, in the COMMIT box's words. What
      # this states is the product rule, at the door it belongs to, naming the verb the maker used.
      # (The line that genuinely must not move is `Maker::Git::History.new`, which dereferences
      # `local.rugged` in its constructor -- hence the refusal check strictly before it.)
      unless FileLayer.current.capabilities.local_worktree?
        return render_save_error(:unprocessable_entity, "Restoring needs a library on a local filesystem.")
      end

      local = Maker::Git::LocalRepo.open(current_user, root)
      return render_save_error(:unprocessable_entity, local.refusal) if local.refusal

      rel = repo_relative_path(node, root)
      content = rel && Maker::Git::History.new(local).blob_at(params[:oid], rel)
      return head :not_found if content.nil?

      if content.bytesize > EDITABLE_MAX_BYTES
        return render_save_error(:unprocessable_entity, "That version is too large to restore here.")
      end
      # A NO-OP RESTORE IS REFUSED RATHER THAN PERFORMED. Writing identical bytes creates a pending
      # edit that RepoCommitsController#reconcile immediately drops as :unchanged -- so the button
      # appears to do nothing, which is indistinguishable from the feature being broken. Refusing
      # says what happened.
      if content == FileLayer.current.read(current_user, node_id: node.node_id)
        return render_save_error(:unprocessable_entity, "That version is already what is on disk.")
      end

      # THE SAME DOOR THE EDITOR'S SAVE USES, with `replace: true`, which REUSES the node -- a
      # delete-then-create passes any bytes-oriented test while orphaning every attachment, BOM line
      # and tag pointing at it (§14a).
      Maker::Addons::LibraryOutput.write_bytes!(current_user, parent_node_id: node.parent_node_id,
                                                name: node.name, bytes: content, replace: true)
      Maker::RepoEdit.record!(user: current_user, repo_root_node_id: root.node_id, node_id: node.node_id)
      redirect_to file_path(node.node_id), notice: "Restored #{node.name}. Review it in the commit box."
    rescue FileLayer::FetchError
      render_save_error(:service_unavailable, UNREACHABLE)
    end
  end
end
