module Projects
  # The owner's project by the member route's `:id`, loaded first by ProjectsController and the member
  # doors split out of it. Scoped to `current_user.projects`, so another account's slug is a 404. Not a
  # `before_action` of its own, because ProjectsController runs it for only some actions.
  module MemberScoped
    private

    def set_project
      @project = current_user.projects.find_by!(slug: params[:id])
    end
  end
end
