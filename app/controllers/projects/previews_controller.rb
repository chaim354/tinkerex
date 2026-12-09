module Projects
  # The owner's preview of their project's public page.
  class PreviewsController < ApplicationController
    include MemberScoped

    before_action :set_project

    # GET /projects/:id/preview: what a visitor sees, at any visibility.
    #
    # Builds the same Project::Publication the public page uses; it reads `project.user` and no
    # session, so nothing public needs a session-aware branch. This route does not relax the public
    # gate: /u/:handle/:slug still 404s a private project to everyone, its owner included
    # (project_preview_test.rb asserts both).
    #
    # The links are the visitor's, not rewritten to /files/:id: `Publication#file_url_for` is the one
    # answer to where a file link points. On a private project they 404, as a visitor's would, and
    # the banner says so.
    #
    # No handle, no preview: every URL is /u/<handle>/<slug> and a nil handle raises
    # UrlGenerationError. The refusal lands on the Publishing tab, where one can be claimed.
    def show
      if current_user.handle.blank?
        return redirect_to publishing_project_path(@project),
                           alert: "Choose a handle first — a public page lives at /u/<handle>/#{@project.slug}. " \
                                  "You can claim one here."
      end

      @pub = @project.publication
    end
  end
end
