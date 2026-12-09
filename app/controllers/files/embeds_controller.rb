module Files
  # A FILE'S PREVIEW AREA ALONE, IN THE BARE `embed` LAYOUT, split out of FilesController's `embed`
  # action (2026-12-09); the route, helper and page are unchanged.
  class EmbedsController < ApplicationController
    include FileLayerRescues
    # `#viewer_state_for` — the same viewer answer FilesController#show asks (FileViewer).
    include FileViewer
    # The editability rule and the HTML sandbox frame, shared with FilesController#show.
    include FileEditing

    # GET /files/:id/embed — FilesController#show's PREVIEW AREA ALONE, in the bare `embed` layout (2026-11-19, embedded
    # files): what a project page's File block frames. The same five answers FilesController#show gives the area — the
    # viewer, the editability rule, the git root that decides whether a save records a pending edit, the
    # Markdown file's rendered view and an HTML file's sandbox frame — asked the same way, so a file
    # cannot be editable on its page and read-only in its block, or the other way round. Nothing else of
    # FilesController#show: no notes, links, history or attach control, which is the file page's, one click away.
    #
    # A FRAME, SO A MISSING FILE ANSWERS IN THE FRAME (Files::InspectorsController's rule): the class-level rescue_from
    # redirects to the Library, which would draw the whole Files page inside the project's block.
    def show
      @node = current_user.nodes.present.find_by(node_id: params[:id], kind: "file")
      return render("files/embed_gone", layout: "embed", status: :not_found) unless @node

      @viewer = viewer_state_for(@node)
      @info = @viewer.info
      @repo_root = Library::WorkingTree.new(current_user).root_for(@node)
      @editable = editable_here?(@node, @viewer.kind, @repo_root)
      if @viewer.kind == :text && @info&.content_token && Maker::FileAttachment.markdown?(@node.name)
        @markdown = Maker::MarkdownFile.for(user: current_user, node: @node, size: @info.size,
                                            tree: Maker::LibraryTree.new(current_user))
      end
      @html_frame_url = html_frame_url_for(@node, @info)
      render layout: "embed"
    rescue FileLayer::NotFound
      render "files/embed_gone", layout: "embed", status: :not_found
    end
  end
end
