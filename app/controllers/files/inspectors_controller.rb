module Files
  # THE LIBRARY'S RIGHT-HAND PANEL FOR ONE FILE, split out of FilesController's `inspector` action
  # (2026-12-09); the route, helper and frame are unchanged.
  class InspectorsController < ApplicationController
    include FileLayerRescues
    # `#current_thumbnail` (FileViewer, since 2026-10-21).
    include FileViewer
    # "Edit in <Addon>" — #addon_origins_for, the same lookup FilesController#index and #show make.
    include AddonOrigins
    # The attach control's two halves and the file's library path, shared with FilesController#show.
    include FileDetails

    # GET /files/:id/inspector — the Library's right-hand panel for ONE selected file (structural
    # redesign spec §5.2, slice 3), a Turbo Frame body rendered without the layout. Everything here is
    # about one node, so its cost is constant in the size of the folder (page_query_budget_test.rb).
    #
    # `current_thumbnail` ASKS FOR THE EXISTING ROW FIRST, so a panel opened again and again never
    # re-enqueues a failed render — files-preview.md's Enqueue asymmetry (`call` resets `failed`) —
    # and heals a lost one at most once per `Enqueue::STALLED_AFTER`.
    #
    # A MISSING NODE ANSWERS A FRAME, NOT THE CONTROLLER'S REDIRECT: rescue_from sends HTML to
    # files_path, which inside a frame would put the whole Library into the panel. That holds for the
    # port's NotFound too — a node tombstoned between the lookup and the `stat` — hence the rescue
    # below, which the class-level rescue_from would otherwise turn into that redirect.
    def show
      @node = current_user.nodes.present.find_by(node_id: params[:id], kind: "file")
      return render("files/inspector_gone", layout: false, status: :not_found) unless @node

      @info = FileLayer.current.stat(current_user, node_id: @node.node_id)
      token = @info&.content_token
      @thumbnail = token && current_thumbnail(@node, token)
      @attached_projects, @projects = attach_choices_for(@node)
      @note_count = current_user.maker_notes.where(node_id: @node.node_id).count
      @addon_origins = addon_origins_for([ @node.node_id ])
      @library_path = library_path_for(@node)
      # RENAME OR MOVE IS NOT OFFERED INSIDE A GIT WORKING TREE (F) — FilesController#show's walk, asked here too, so
      # the panel and the page hide the control for the same files Files::RenamesController and Files::MovesController refuse.
      @repo_root = Library::WorkingTree.new(current_user).root_for(@node)
      render layout: false
    rescue FileLayer::NotFound
      render "files/inspector_gone", layout: false, status: :not_found
    end
  end
end
