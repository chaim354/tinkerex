module Models
  # Attaching a model to projects, and detaching it.
  #
  # Attach is a link, never a move: the model's live files become the project's attachment rows, so
  # the model stays where it is and can be in several projects. The project's Models panel is
  # derived from those rows (Project::Models).
  #
  # Detach deletes only this project's rows for the files the model owns: nothing moves or leaves the
  # library. Both the model page and the project page's picker (`return_to=project`) post here.
  class ProjectsController < ApplicationController
    before_action :set_model

    # POST /models/:model_id/projects { project_id (slug), return_to? }
    #
    # A dismissed model is refused: every list of models leaves it out, so an attach would write rows
    # for a card the panel never draws. Its page offers no dropdown; this catches a stale page or a
    # crafted POST.
    def create
      if @model.dismissed_at.present?
        return redirect_back_or_to(model_path(@model),
                                   alert: "#{@model.title} was removed from the catalog, so it can't be attached.")
      end

      project = current_user.projects.find_by!(slug: params.require(:project_id).to_s)
      if project.status == "archived"
        return redirect_back_or_to(model_path(@model),
                                   alert: "#{project.name} is archived — unarchive it to attach models.")
      end

      result = project.attach_model(@model)
      if result.relocation == :empty_model
        return redirect_back_or_to(model_path(@model), alert: "That model has no files to attach.")
      end

      notice = result.created ? "Attached #{@model.title} to #{project.name}." : "#{@model.title} is already in #{project.name}."
      if params[:return_to] == "project"
        redirect_to project_path(project, anchor: "models"), notice:
      else
        redirect_back_or_to model_path(@model), notice:
      end
    end

    # DELETE /models/:model_id/projects/:id (the project's slug)
    def destroy
      project = current_user.projects.find_by!(slug: params[:id].to_s)
      # The table, not `project.file_attachments`: that association is ordered, and DELETE ... ORDER BY
      # is not portable. FileAttachment has no callbacks to skip.
      #
      # `attachable_type` is not redundant: a project and a model can share an id, and without it this
      # would delete the model's own rows.
      #
      # Only the files this model owns (the oldest model per file, the rule the Models panel uses): a
      # file shared with an older model belongs to that model's link and stays. Tombstoned files
      # included, since their rows are still this model's to clean up.
      node_ids = @model.file_attachments.pluck(:node_id)
      owners = current_user.model_owners_by_node(node_ids)
      removed = current_user.file_attachments
                            .where(attachable_type: "Project", attachable_id: project.id,
                                   node_id: node_ids.select { |id| owners[id] == @model.id })
                            .delete_all
      # The count decides the notice, so a stale page or second click is not told it detached anything.
      notice = removed.zero? ? "#{@model.title} wasn't in #{project.name}." : "Detached #{@model.title} from #{project.name}."
      redirect_back_or_to project_path(project), notice:
    end

    private

    def set_model
      @model = current_user.models.find_by!(slug: params[:model_id].to_s)
    end
  end
end
