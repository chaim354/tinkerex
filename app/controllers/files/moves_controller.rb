module Files
  # Move a file to a folder from the browser. Files::RenamesController is its twin.
  class MovesController < ApplicationController
    include FileLayerRescues
    include FileRenaming

    # Files only (FOLDERS_NOT_YET). That also keeps Node::Move's missing cycle guard out of reach: a
    # file has no descendants to land under. Letting folders through needs that guard first, or
    # share's rename() answers EINVAL and the user sees a retryable error that can never succeed.
    def update
      node = current_user.nodes.present.find_by!(node_id: params[:id])
      return redirect_to(rename_move_landing(node), alert: FOLDERS_NOT_YET) unless node.file?
      if in_working_tree?(node)
        return redirect_to(rename_move_landing(node), alert: "Files inside a repository are moved in git, not here.")
      end

      # "" is the library root (the chooser's answer). A missing key is not: guessing the root would
      # send the file to the top of the library when the caller forgot. A non-String is refused too,
      # before it can reach a column as an Array.
      raw = params[:parent_node_id]
      return redirect_to(rename_move_landing(node), alert: "Choose a folder to move it to.") unless raw.is_a?(String)

      parent_id = raw.presence
      dest = parent_id && current_user.nodes.present.find_by(node_id: parent_id, kind: "dir")
      if parent_id && dest.nil?
        return redirect_to(rename_move_landing(node), alert: "That folder isn't in your library any more.")
      end

      node.move_to(parent_node_id: parent_id)
      redirect_to rename_move_landing(node), notice: "Moved #{node.name} to #{dest&.name || 'the library root'}."
    rescue Node::Move::Collision
      redirect_to rename_move_landing(node),
                  alert: "Something named #{node.name} is already in #{dest&.name || 'the library root'}."
    rescue FileLayer::UnsupportedOperation
      # A name on disk the catalog had not seen, s3's copy cap, or the sync server's 409. The file
      # stays where it was, and the sentence says so.
      redirect_to rename_move_landing(node),
                  alert: "#{node.name} can't be moved to #{dest&.name || 'the library root'}; it is still where it was."
    rescue Node::Move::InvalidName
      # The name is the node's own (a device can sync one no web door would mint, on chunk_remote),
      # so there is nothing to correct in this form; the way out is the rename beside it.
      redirect_to rename_move_landing(node),
                  alert: "#{node.name} can't be moved here: its name holds a character the library " \
                         "can't use. Rename it first."
    end
  end
end
