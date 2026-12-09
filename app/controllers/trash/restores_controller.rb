module Trash
  class RestoresController < ApplicationController
    include TrashOrigins

    # POST /trash/:id/restore: one call to the port's `undelete` on every backend.
    #
    # Only the port can restore. On share/s3 it moves the bytes back to an observable path first and
    # then revives the node; clearing the tombstone alone would leave a live node with no
    # storage_path, invisible to the scan, unreadable, and its bytes purged with the trash.
    #
    # An orphaned restore (its folder tombstoned too) raises UnsupportedOperation, rescued in
    # TrashOrigins (CLAUDE.md §14a).
    #
    # It lands back on Trash, where the next restore is, and the notice names the folder the file
    # is now in.
    def create
      info = FileLayer.current.undelete(current_user, node_id: params[:id])
      redirect_to trash_index_path, notice: restored_sentence(info)
    end

    private

    # "Restored NAME to FOLDER.", read from the catalog the undelete just revived. A broken ancestor
    # chain names nothing rather than claim the root.
    def restored_sentence(info)
      parent = current_user.nodes.where(node_id: info.node_id).pick(:parent_node_id)
      path = current_user.library_tree.path_for(parent)
      return "Restored #{info.name}." if path.nil?

      "Restored #{info.name} to #{path.presence || "the top of the Library"}."
    end
  end
end
