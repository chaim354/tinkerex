module Files
  # MOVE A FILE TO A FOLDER FROM THE BROWSER, split out of FilesController's `move` action
  # (2026-12-09); the route, helper and answers are unchanged. Files::RenamesController is its twin.
  class MovesController < ApplicationController
    include FileLayerRescues
    include FileRenaming

    # FILES ONLY, like Files::RenamesController (FOLDERS_NOT_YET, whose header covers this door too). That is also what keeps Maker::MoveNode's missing
    # cycle guard out of reach: a file has no descendants to land under. The slice that lets a folder
    # through owes MoveNode that guard (its header), measured here once already — without it share's
    # rename() answers EINVAL, Share#move raises that as FetchError, and this controller maps it to the
    # RETRYABLE "Couldn't reach your library", a retry that can never succeed.
    def update
      node = current_user.nodes.present.find_by!(node_id: params[:id])
      return redirect_to(rename_move_landing(node), alert: FOLDERS_NOT_YET) unless node.file?
      if in_working_tree?(node)
        return redirect_to(rename_move_landing(node), alert: "Files inside a repository are moved in git, not here.")
      end

      # "" IS THE LIBRARY ROOT — the chooser's answer for it (lib/file_chooser.js), written into the
      # hidden field by shared/_folder_field. A MISSING KEY IS NOT: Share#move's own header records
      # that a nil parent cannot tell "move to the root" from "the caller forgot", and guessing the
      # root sends the file to the top of the library. A non-String (`parent_node_id[]=x`) is refused
      # with it, before it can reach a column as an Array.
      raw = params[:parent_node_id]
      return redirect_to(rename_move_landing(node), alert: "Choose a folder to move it to.") unless raw.is_a?(String)

      parent_id = raw.presence
      dest = parent_id && current_user.nodes.present.find_by(node_id: parent_id, kind: "dir")
      if parent_id && dest.nil?
        return redirect_to(rename_move_landing(node), alert: "That folder isn't in your library any more.")
      end

      Maker::MoveNode.call(current_user, node:, new_parent_node_id: parent_id)
      redirect_to rename_move_landing(node), notice: "Moved #{node.name} to #{dest&.name || 'the library root'}."
    rescue Maker::MoveNode::Collision
      redirect_to rename_move_landing(node),
                  alert: "Something named #{node.name} is already in #{dest&.name || 'the library root'}."
    rescue FileLayer::UnsupportedOperation
      # Files::RenamesController's arm, for a move (UX audit D10): a name on disk the catalog had not seen, s3's copy
      # cap, the sync server's 409. The file stays where it was, and the sentence says so.
      redirect_to rename_move_landing(node),
                  alert: "#{node.name} can't be moved to #{dest&.name || 'the library root'}; it is still where it was."
    rescue Maker::MoveNode::InvalidName
      # The name is the node's OWN, so there is nothing to correct in the form; it is reachable on
      # chunk_remote, where a device can sync a name (a backslash) no web door would mint. The way out
      # is the rename beside this control, which does take a new name — so the sentence says that, and
      # not MoveNode's own message (`"a\\b" is not a valid file name`, the inspect of a String).
      redirect_to rename_move_landing(node),
                  alert: "#{node.name} can't be moved here: its name holds a character the library " \
                         "can't use. Rename it first."
    end
  end
end
