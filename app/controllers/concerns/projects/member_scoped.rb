module Projects
  # THE OWNER'S PROJECT BY THE MEMBER ROUTE'S `:id` — what ProjectsController and the member doors
  # split out of it (Projects::ArchivesController, PreviewsController, PublishingsController) all
  # load first. Scoped to `current_user.maker_projects`, so another account's slug is a 404.
  # Not a `before_action` of its own: ProjectsController runs it for four of its seven actions.
  module MemberScoped
    private

    def set_project
      @project = current_user.maker_projects.find_by!(slug: params[:id])
    end
  end
end
