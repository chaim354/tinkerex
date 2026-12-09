module Files
  # RENAME A FILE FROM THE BROWSER, split out of FilesController's `rename` action (2026-12-09); the
  # route, helper and answers are unchanged. Files::MovesController is its twin.
  class RenamesController < ApplicationController
    include FileLayerRescues
    include FileRenaming

    # PATCH /files/:id/rename {name, return_to?} and PATCH /files/:id/move {parent_node_id, return_to?}
    # — RENAME AND MOVE TO FOLDER, FROM THE BROWSER (F; user stories 1.3 and 4.7). Both are
    # Maker::MoveNode, the one door that keeps the node_id (so every attachment, BOM link and tag
    # survives) and that checks the source, the parent and the leaf's SHAPE. It raises Collision for
    # a taken name before the port is asked — the one refusal a maker hits routinely, so it is
    # answered as a sentence on the page they came from. UnsupportedOperation (a file on disk the
    # catalog had not yet seen, the sync server's 409) is answered the same way since the UX audit's
    # D10 (2026-11-02), in the door's words rather than the port's message; FetchError keeps the
    # FileLayerRescues mapping (an unmounted share), the way every other port door here answers it.
    #
    # FILES ONLY, AND THAT REFUSAL COMES FIRST — FOLDERS_NOT_YET (FileRenaming) says why.
    #
    # A NODE INSIDE A GIT WORKING TREE IS REFUSED HERE AS WELL AS HIDDEN IN THE VIEWS: bytes git owns
    # never go through the port (docs/invariants/git-editing.md), and a rename git did not make reads
    # to git as a deletion plus an untracked file. Hiding the form is the courtesy and this is the
    # rule — the split FilesController#update keeps for its size cap.
    #
    # A RENAME MINTS A LEAF NAME, so it asks both halves of the door check §14b names: MoveNode's
    # `leaf!` is the syntax half, and Library::ReservedNames is asked here. On share and s3 the port
    # would refuse a reserved name too, but as a NotFound this controller turns into "File not found."
    # about a file in plain sight; on chunk_remote nothing downstream refuses one at all.
    def update
      node = current_user.nodes.present.find_by!(node_id: params[:id])
      return redirect_to(rename_move_landing(node), alert: FOLDERS_NOT_YET) unless node.file?
      if in_working_tree?(node)
        return redirect_to(rename_move_landing(node), alert: "Files inside a repository are renamed in git, not here.")
      end

      # STRIPPED, as the New folder door strips (LibraryFoldersController#create): a typed name
      # with a stray space is a typo, not a name. BLANK IS REFUSED rather than handed on, because
      # MoveNode reads a blank name as "keep the name" — right for a move, and for a rename a report
      # of "Renamed" that changed nothing.
      name = params[:name].is_a?(String) ? params[:name].strip : params[:name]
      return redirect_to(rename_move_landing(node), alert: "Type the new name first.") if name.blank?
      # `valid_leaf_name?` FIRST because ReservedNames is defined over leaves; a name that is not one
      # is MoveNode's to refuse below, with its own reason.
      if Maker::MoveNode.valid_leaf_name?(name) && Library::ReservedNames.reserved?(name)
        return redirect_to(rename_move_landing(node),
                           alert: "That name isn't allowed: #{name.inspect} is kept for the library's own files.")
      end

      Maker::MoveNode.call(current_user, node:, new_parent_node_id: node.parent_node_id, new_name: name)
      redirect_to rename_move_landing(node), notice: "Renamed to #{node.name}."
    rescue Maker::MoveNode::Collision
      redirect_to rename_move_landing(node), alert: "Something named #{name} is already in this folder."
    rescue FileLayer::UnsupportedOperation
      # THE PORT'S REFUSAL, ON THE PAGE THE RENAME CAME FROM (UX audit D10), in words rather than its
      # message -- and NEUTRAL words: usually the name is taken (a file on disk the scan has not seen
      # yet, or the sync server's 409), but s3 also refuses to rename an object over its copy cap, and
      # "the name is taken" would send the maker through every name they can think of.
      redirect_to rename_move_landing(node),
                  alert: "#{node.name} couldn't be renamed to #{name}; it is unchanged. If something in this folder already has that name, choose another."
    rescue Maker::MoveNode::InvalidName => e
      redirect_to rename_move_landing(node), alert: "That name isn't allowed: #{e.message}."
    end
  end
end
