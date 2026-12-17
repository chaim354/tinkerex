module Projects
  # Log entries for a project (the `build_log` panel, labelled "Log"). Create is nested under a
  # project; destroy is shallow. The web permits the body only: no form here sends `entry_type`,
  # which the desktop client still sets through v1 and which no page shows.
  class BuildLogEntriesController < ApplicationController
    include Projects::PanelReturn

    def create
      project = current_user.projects.find_by!(slug: params[:project_id])
      entry = project.build_log_entries.new(entry_params.merge(user: current_user))
      if entry.save
        redirect_to project_path(project), notice: "Added the log entry."
      else
        redirect_to project_panel_path(project, "build_log"), alert: entry.errors.full_messages.to_sentence
      end
    end

    def destroy
      entry = current_user.build_log_entries.find(params[:id])
      project = entry.project
      entry.destroy!
      redirect_to project_path(project), notice: "Deleted the log entry."
    end

    private

    def entry_params
      params.require(:build_log_entry).permit(:body)
    end
  end
end
