module Public
  # GET /u/:handle/:slug: one project, read-only, for anyone.
  #
  # Every question the page asks goes to one object, `Project::Publication`, so the page and the file
  # route (Public::FilesController) can never disagree about what is public. Deliberately not a
  # mirror of ProjectsController#show's ivars, which carry editing affordances a visitor must not see.
  class ProjectsController < BaseController
    def show
      @pub = public_project!
      @project = @pub.project
    end
  end
end
