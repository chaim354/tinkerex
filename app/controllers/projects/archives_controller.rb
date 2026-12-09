module Projects
  # PATCH /projects/:id/unarchive — return an archived project to the live list. The archive itself
  # is ProjectsController#destroy; this is its inverse, the archive's removal.
  class ArchivesController < ApplicationController
    include MemberScoped

    before_action :set_project

    # The inverse of ProjectsController#destroy (which archives). Redirects to the live list, where
    # the project has just reappeared — landing back on the archived view it left would read as a
    # no-op.
    def destroy
      @project.unarchive!
      # THE BUTTON'S VERB (UX audit B7): the control reads "Unarchive", so the notice does too.
      redirect_to projects_path, notice: "Unarchived #{@project.name}."
    end
  end
end
