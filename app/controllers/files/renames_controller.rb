module Files
  # Rename a file from the browser. Files::MovesController is its twin.
  class RenamesController < ApplicationController
    include FileLayerRescues
    include FileRenaming

    # PATCH /files/:id/rename {name, return_to?}. Node::Move keeps the node_id, so every attachment,
    # BOM link and tag survives. A taken name (Collision) and the port's UnsupportedOperation are
    # answered as a sentence on the page the rename came from; FetchError keeps the FileLayerRescues
    # mapping.
    #
    # Files only, and that refusal comes first (FOLDERS_NOT_YET says why).
    #
    # A node inside a git working tree is refused here as well as hidden in the views: bytes git owns
    # never go through the port (docs/invariants/git-editing.md), and a rename git did not make reads
    # as a deletion plus an untracked file. Hiding the form is the courtesy; this is the rule.
    #
    # A rename mints a leaf name, so it asks both halves of the door check (§14b): Node::Move's
    # `leaf!` for syntax, Library::ReservedNames here. On share and s3 the port would refuse a
    # reserved name as a misleading NotFound; on chunk_remote nothing downstream refuses it at all.
    def update
      node = current_user.nodes.present.find_by!(node_id: params[:id])
      return redirect_to(rename_move_landing(node), alert: FOLDERS_NOT_YET) unless node.file?
      if in_working_tree?(node)
        return redirect_to(rename_move_landing(node), alert: "Files inside a repository are renamed in git, not here.")
      end

      # Stripped, as the New folder door strips. Blank is refused, because Node::Move reads a blank
      # name as "keep the name" and the page would report a rename that changed nothing.
      name = params[:name].is_a?(String) ? params[:name].strip : params[:name]
      return redirect_to(rename_move_landing(node), alert: "Type the new name first.") if name.blank?
      # `valid_leaf_name?` first, because ReservedNames is defined over leaves; a name that is not one
      # is Node::Move's to refuse below.
      if Node.valid_leaf_name?(name) && Library::ReservedNames.reserved?(name)
        return redirect_to(rename_move_landing(node),
                           alert: "That name isn't allowed: #{name.inspect} is kept for the library's own files.")
      end

      node.move_to(parent_node_id: node.parent_node_id, name:)
      redirect_to rename_move_landing(node), notice: "Renamed to #{node.name}."
    rescue Node::Move::Collision
      redirect_to rename_move_landing(node), alert: "Something named #{name} is already in this folder."
    rescue FileLayer::UnsupportedOperation
      # Neutral words on purpose: usually the name is taken, but s3 also refuses to rename an object
      # over its copy cap, and "the name is taken" would send the maker through every name they know.
      redirect_to rename_move_landing(node),
                  alert: "#{node.name} couldn't be renamed to #{name}; it is unchanged. If something in this folder already has that name, choose another."
    rescue Node::Move::InvalidName => e
      redirect_to rename_move_landing(node), alert: "That name isn't allowed: #{e.message}."
    end
  end
end
