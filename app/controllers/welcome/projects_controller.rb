module Welcome
  # GET and POST /welcome/:track/project — the wizard's Project step (WelcomeController's header).
  class ProjectsController < ApplicationController
    include Wizard

    def new
      @project = current_user.maker_projects.new(kind: track == "models" ? "print" : "mixed")
    end

    def create
      @project = current_user.maker_projects.new(project_attributes)
      result = Maker::CreateProject.call(current_user, @project)
      return render(:new, status: :unprocessable_entity) unless result.created?

      # A PROJECT MADE HERE ENDS THE PENDING STATE, not Done, which is a page a closed tab never
      # reaches: a person who made a project and walked away must not be sent back to make a second.
      finish_onboarding!
      redirect_to welcome_files_path(track:, project: @project.slug), notice: result.notice, alert: result.alert
    end

    private

    def project_attributes
      attrs = params.require(:project).permit(:name, :description, :kind)
      attrs[:kind] = "print" if track == "models"
      attrs
    end
  end
end
