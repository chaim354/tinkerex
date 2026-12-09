# What Files::RenamesController and Files::MovesController share: the folder refusal, the working
# tree check and where either lands, so the two doors refuse the same nodes in the same words.
module FileRenaming
  extend ActiveSupport::Concern

  # Folders are refused until Share#move rewrites the subtree's paths in the same call. Today it
  # rewrites only the folder's own row, so every file inside answers "File not found." until the next
  # scan, and nested folders come back under new node_ids; s3 refuses a folder move and chunk_remote
  # moves the subtree whole. Do not remove this check except together with that port change.
  # Anything that is not a file is refused, symlinks included.
  FOLDERS_NOT_YET = "Folders can't be renamed or moved from the browser yet.".freeze

  private

  # The same walk the file page and the inspector make into `@repo_root`, so the views hide the
  # control for exactly the nodes these doors refuse.
  def in_working_tree?(node) = Library::WorkingTree.new(current_user).in_working_tree?(node)

  # `return_to` is an allowlisted flag, not a URL, so it cannot become an open redirect. "library"
  # returns to the folder the file is in now (Node::Move reloads it), selected; otherwise the file's
  # page. A refused folder has no file page, so it lands in the listing that shows it.
  def rename_move_landing(node)
    return files_path(folder: node.parent_node_id) unless node.file?
    return files_path(folder: node.parent_node_id, selected: node.node_id) if params[:return_to] == "library"

    file_path(node.node_id)
  end
end
