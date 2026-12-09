module Projects
  # The owner's preview of their project's public page.
  class PreviewsController < ApplicationController
    include MemberScoped

    before_action :set_project

    # GET /projects/:id/preview — what a visitor sees, at any visibility, for the owner (story 5.1).
    #
    # THE SAME OBJECT THE PUBLIC PAGE USES, BUILT DIRECTLY. Maker::PublicProject takes the project
    # alone, reads `project.user` for every query and port call, and consults no session anywhere —
    # so building one here needs no change to Public::BaseController and no session-aware branch
    # inside it. What this route does NOT do is relax the public gate: /u/:handle/:slug still 404s a
    # private project to everyone, its owner included, and project_preview_test.rb asserts both
    # halves in the same file so the pair cannot drift.
    #
    # THE LINKS ARE THE VISITOR'S, NOT THE OWNER'S. `Maker::PublicProject#file_url_for` is the ONE
    # answer to "where does this file's link point" — the reason that class exists — so the preview
    # does not rewrite them to /files/:id. For an unlisted or public project they work identically
    # for the maker and for a stranger, which is the case a maker previews for; for a private one
    # they 404, which is precisely what a visitor gets, and the banner says so.
    #
    # NO HANDLE, NO PREVIEW. Every URL on the page is /u/<handle>/<slug>, and `public_file_path(nil,
    # …)` raises UrlGenerationError against the route's own handle constraint. Maker::Project already
    # refuses to PUBLISH without a handle; refusing to preview is the same rule, and the refusal lands
    # ON the edit area's Publishing tab, whose form claims one, rather than at a dead end.
    def show
      if current_user.handle.blank?
        return redirect_to publishing_project_path(@project),
                           alert: "Choose a handle first — a public page lives at /u/<handle>/#{@project.slug}. " \
                                  "You can claim one here."
      end

      @pub = Maker::PublicProject.new(@project)
    end
  end
end
