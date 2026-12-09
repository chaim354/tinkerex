# --- Rename and move (F) ------------------------------------------------------------------
#
# What Files::RenamesController and Files::MovesController share: the folder refusal, the working
# tree check and where either lands. One concern, so the two doors refuse the same nodes in the same
# words and land in the same place.
module FileRenaming
  extend ActiveSupport::Concern

  # FOLDERS ARE REFUSED BY #rename AND #move UNTIL Share#move REWRITES THE SUBTREE'S PATHS IN THE
  # SAME CALL. Today it rewrites only the moved folder's own row: every node beneath keeps a stale
  # storage_path until the next scan pairs it back (FileLayer::Subtree's header; §14a), so on share
  # every file inside a renamed folder answers "File not found." until then, and nested folders come
  # back from that scan under new node_ids. s3 refuses a folder move outright and chunk_remote's
  # server moves the subtree whole — three answers to one click, the first of them wrong. Do not
  # "simplify" the check away: lift it with that port change, as its own slice. Anything that is not
  # a FILE is refused, a symlink included — the Library already lists one in the folder branch.
  FOLDERS_NOT_YET = "Folders can't be renamed or moved from the browser yet.".freeze

  private

  # THE SAME WALK FilesController#show and Files::InspectorsController#show make into `@repo_root`,
  # which is what decides whether their views offer the control at all — so the views hide it for
  # exactly the nodes these doors refuse.
  def in_working_tree?(node) = Library::WorkingTree.new(current_user).in_working_tree?(node)

  # WHERE A RENAME OR MOVE LANDS, whichever way it went. `return_to` IS AN ALLOWLISTED FLAG, NOT A
  # URL — the attach control's rule (Projects::AttachmentsController#attach_redirect_path), so it
  # cannot become an open redirect. "library" is the inspector: back to the Library at the folder
  # the file is in NOW (Node::Move reloads the node it moved), selected so its panel reopens on the
  # result; otherwise the file's own page. A FOLDER (refused, FOLDERS_NOT_YET) has no file page, so
  # it lands in the listing that shows it, the one its refusal is about.
  def rename_move_landing(node)
    return files_path(folder: node.parent_node_id) unless node.file?
    return files_path(folder: node.parent_node_id, selected: node.node_id) if params[:return_to] == "library"

    file_path(node.node_id)
  end
end
