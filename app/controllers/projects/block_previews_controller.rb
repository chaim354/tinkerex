module Projects
  # A THIRD READ-ONLY HELPER JOINED THE DRAWER'S TWO CONVERSIONS (2026-09-09, content blocks; spec
  # §6): `preview` renders a text block's Markdown. It is the same thing the other two are
  # (Projects::LayoutTextsController, Projects::LayoutDraftsController) — a conversion the editor
  # asks for and nothing writes — and it is project-scoped for the same reason they are: the door
  # must be the owner's alone.
  class BlockPreviewsController < ApplicationController
    # PREVIEW NEEDS THE PROJECT AND NOTHING ELSE: Projects::LayoutScoped's filter also builds the
    # folder listing, a files query a Markdown render does not want to pay per keystroke (found in
    # review).
    before_action :set_project_only

    # THE TEXT BLOCK'S PREVIEW (2026-09-09, content blocks; spec §6): the SAME Maker::Markdown both
    # pages render a block with, so what the maker sees while typing is what the page will show —
    # a second renderer here would be a preview that lies. 422 over the body cap rather than a
    # truncated render, for the same reason: a truncated preview says the block is shorter than it
    # is. Read-only, owner-scoped by #set_project_only's `find_by!`, and it writes nothing.
    def create
      markdown = params[:markdown].to_s
      return head :unprocessable_entity if markdown.bytesize > Maker::ProjectBlock::BODY_MAX

      render html: Maker::Markdown.render(markdown), content_type: "text/html"
    end

    private

    def set_project_only
      @project = current_user.maker_projects.find_by!(slug: params[:project_id])
    end
  end
end
