module Projects
  # Renders a text block's Markdown for the page editor. Like the drawer's two conversions, it is
  # read-only and project-scoped, so the door is the owner's alone.
  class BlockPreviewsController < ApplicationController
    # Only the project: Projects::LayoutScoped's filter also builds the folder listing, a files
    # query not worth paying per keystroke.
    before_action :set_project_only

    # The same Markdown renderer the pages use, so the preview cannot differ from the page. 422 over
    # the body cap rather than a truncated render, which would misstate the block's length. Writes
    # nothing; owner-scoped by #set_project_only's `find_by!`.
    def create
      markdown = params[:markdown].to_s
      return head :unprocessable_entity if markdown.bytesize > ProjectBlock::BODY_MAX

      render html: Markdown.render(markdown), content_type: "text/html"
    end

    private

    def set_project_only
      @project = current_user.projects.find_by!(slug: params[:project_id])
    end
  end
end
