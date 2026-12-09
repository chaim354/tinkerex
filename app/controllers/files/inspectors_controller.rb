module Files
  # The Library's right-hand panel for one selected file, a Turbo Frame body without the layout.
  # Its cost is constant in the size of the folder (page_query_budget_test.rb).
  class InspectorsController < ApplicationController
    include FileLayerRescues
    include FileViewer
    # "Edit in <Addon>", the same lookup FilesController#index and #show make.
    include AddonOrigins
    # The attach control and the file's library path, shared with FilesController#show.
    include FileDetails

    # `current_thumbnail` asks for the existing row first, so reopening the panel never re-enqueues
    # a failed render (files-preview.md, the Enqueue asymmetry).
    #
    # A missing node answers inside the frame, not with the controller's redirect, which would put
    # the whole Library into the panel. That includes the port's NotFound for a node tombstoned
    # between the lookup and the `stat`, hence the rescue.
    def show
      @node = current_user.nodes.present.find_by(node_id: params[:id], kind: "file")
      return render("files/inspector_gone", layout: false, status: :not_found) unless @node

      @info = FileLayer.current.stat(current_user, node_id: @node.node_id)
      token = @info&.content_token
      @thumbnail = token && current_thumbnail(@node, token)
      @attached_projects, @projects = attach_choices_for(@node)
      @note_count = current_user.notes.where(node_id: @node.node_id).count
      @addon_origins = addon_origins_for([ @node.node_id ])
      @library_path = library_path_for(@node)
      # Rename and move are not offered inside a git working tree; asked here as on the file page so
      # the panel hides the controls for the same files Files::RenamesController and MovesController refuse.
      @repo_root = Library::WorkingTree.new(current_user).root_for(@node)
      render layout: false
    rescue FileLayer::NotFound
      render "files/inspector_gone", layout: false, status: :not_found
    end
  end
end
