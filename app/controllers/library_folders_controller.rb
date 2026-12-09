class LibraryFoldersController < ApplicationController
  include LibraryDirLookup

  # POST /library/folders {parent_node_id, name}: create one child dir. Bad names are a 422 the
  # chooser's modal shows inline. `create_child!` is find-or-create, so the duplicate check runs first.
  def create
    name   = params[:name].to_s.strip
    parent = resolve_dir(params[:parent_node_id])
    return folder_error("Folder name can't be blank.") if name.blank?
    # Checked at the door because chunk_remote has no name check downstream: syntax
    # (Node.valid_leaf_name?), then the library's reserved namespace, always together (§14b). Never a
    # weaker local check: a `..` or `.trash` dir would reach every device, and a `.trash` directory
    # wedges every delete in a share library.
    return folder_error("That folder name isn't allowed.") unless Node.valid_leaf_name?(name)
    return folder_error("That folder name isn't allowed.") if Library::ReservedNames.reserved?(name)
    if current_user.nodes.present.exists?(parent_node_id: parent&.node_id, name:, kind: "dir")
      return folder_error("A folder named “#{name}” already exists here.")
    end
    # That check only sees folders. A file with the same name is refused by the port on every
    # backend as UnsupportedOperation, rescued below.
    node = current_user.create_library_folder!(parent_node_id: parent&.node_id, name:)
    # The file chooser posts JSON and gets the row back; the top bar's New Folder posts a form and
    # lands in the new folder. JSON first, so an ambiguous Accept (*/*) gets JSON.
    respond_to do |format|
      format.json { render json: { node_id: node.node_id, name: node.name, kind: node.kind }, status: :created }
      format.html { redirect_to files_path(folder: node.node_id), notice: "Created the folder “#{node.name}”." }
    end
  rescue FileLayer::NotFound
    # The port could not place the destination (the parent went away mid-request). A refusal, not a 404.
    folder_error("That folder name isn't allowed.")
  rescue FileLayer::UnsupportedOperation
    # A non-directory already has that name. Its own message, because it is a different fact from
    # "not allowed", and the user can fix it by picking another name (§14a).
    folder_error("Something else here is already named “#{params[:name].to_s.strip}”.")
  end

  private

  def folder_error(message)
    respond_to do |format|
      format.json { render json: { error: message }, status: :unprocessable_entity }
      format.html { redirect_back fallback_location: files_path, alert: message }
    end
  end
end
