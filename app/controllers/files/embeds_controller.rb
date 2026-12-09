module Files
  # A file's preview area alone, in the bare `embed` layout: what a project page's File block frames.
  class EmbedsController < ApplicationController
    include FileLayerRescues
    include FileViewer
    # The editability rule and the HTML sandbox frame, shared with FilesController#show.
    include FileEditing

    # The viewer, editability, git root, Markdown view and HTML frame are asked exactly as
    # FilesController#show asks them, so a file cannot be editable on its page and read-only in its
    # block, or the other way round.
    #
    # A missing file answers inside the frame: the class-level rescue_from redirects to the Library,
    # which would draw the whole Files page inside the project's block.
    def show
      @node = current_user.nodes.present.find_by(node_id: params[:id], kind: "file")
      return render("files/embed_gone", layout: "embed", status: :not_found) unless @node

      @viewer = viewer_state_for(@node)
      @info = @viewer.info
      @repo_root = Library::WorkingTree.new(current_user).root_for(@node)
      @editable = editable_here?(@node, @viewer.kind, @repo_root)
      if @viewer.kind == :text && @info&.content_token && FileAttachment.markdown?(@node.name)
        @markdown = MarkdownFile.for(user: current_user, node: @node, size: @info.size,
                                            tree: current_user.library_tree)
      end
      @html_frame_url = html_frame_url_for(@node, @info)
      render layout: "embed"
    rescue FileLayer::NotFound
      render "files/embed_gone", layout: "embed", status: :not_found
    end
  end
end
