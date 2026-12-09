module Projects
  # PATCH /projects/:id/unarchive: return an archived project to the live list. The inverse of
  # ProjectsController#destroy, which archives.
  class ArchivesController < ApplicationController
    include MemberScoped

    before_action :set_project

    # Redirects to the live list, where the project has just reappeared; landing back on the archived
    # view would read as a no-op.
    def destroy
      @project.unarchive!
      # The control reads "Unarchive", so the notice does too.
      redirect_to projects_path, notice: "Unarchived #{@project.name}."
    end
  end
end
