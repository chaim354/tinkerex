module Projects
  # A project's to-dos (the `tasks` panel): a checklist, open rows first and the done ones folded
  # under "N done". Create is nested; update/destroy are shallow. `taskable` is the project
  # (polymorphic), matching Task's contract. The web sends only `todo` and `done`; a `doing` task,
  # which the desktop client still makes through v1, is an open to-do here.
  #
  # Every action answers twice, and the client chooses: turbo_stream replaces the tasks panel only;
  # html redirects, and is the real no-JS path, not a courtesy. The panel is re-rendered server-side
  # rather than patched in JavaScript, so the split, counts and buttons live only in the partial.
  class TasksController < ApplicationController
    include Projects::PanelReturn

    def create
      project = current_user.projects.find_by!(slug: params[:project_id])
      next_pos = (project.tasks.maximum(:position) || -1) + 1
      task = project.tasks.new(task_params.merge(user: current_user, position: next_pos))
      if task.save
        render_tasks(project, notice: "Added the to-do “#{task.title}”.")
      else
        render_tasks(project, alert: task.errors.full_messages.to_sentence, draft: task.title)
      end
    end

    # One validated write that sets only the status; `Task` derives `completed_at` in the same save,
    # so a refusal is total and the two cannot disagree. Do not split it into separate writes (a
    # bang complete!, an update_column): a refused write could then still persist
    # `status="done", completed_at=NULL`, or mark a task done while losing its new title.
    def update
      task  = project_task!(params[:id])
      attrs = task_params.to_h
      if task.update(attrs)
        notice = if attrs["status"].present?
          task.done? ? "Checked off “#{task.title}”." : "Reopened “#{task.title}”."
        else
          "Saved the to-do “#{task.title}”."
        end
        render_tasks(task.taskable, notice:)
      else
        # A turbo_stream response replaces only the panel, so without the alert the user would be
        # told nothing. `render_tasks` re-queries, so the panel shows the persisted row.
        render_tasks(task.taskable, alert: task.errors.full_messages.to_sentence)
      end
    end

    def destroy
      task = project_task!(params[:id])
      project = task.taskable
      title = task.title
      task.destroy!
      render_tasks(project, notice: "Deleted the to-do “#{title}”.")
    end

    private

    # The one responder. The partial is the same one the project page renders, handed the tasks
    # as its local, not a second copy that could drift.
    #
    # An alert is `@task_error`, not `flash.now[:alert]`: the stream replaces only the panel, so a
    # flash would be drawn by nothing. The partial shows it beside the add field with the refused
    # title still in it. A notice is drawn by re-rendering the layout's flash stack, replaced by
    # class because the stack has no id and is not this controller's markup. The html branch uses a
    # real flash, because there the layout is re-rendered.
    def render_tasks(project, notice: nil, alert: nil, draft: nil)
      respond_to do |format|
        format.turbo_stream do
          @project = project
          @task_error = alert
          @task_draft = draft
          tasks = project.tasks.order(:position, :created_at).to_a
          streams = [ turbo_stream.replace("project-tasks", partial: "projects/tasks", locals: { tasks: }) ]
          if notice
            flash.now[:notice] = notice
            streams << turbo_stream.replace_all(".flash-stack", partial: "layouts/flash")
          end
          render turbo_stream: streams
        end
        # Without JavaScript a refused to-do returns with its panel opened (Projects::PanelReturn).
        format.html { redirect_to (alert ? project_panel_path(project, "tasks") : project_path(project)), notice:, alert: }
      end
    end

    # Project tasks only. An Item-scoped or unscoped task reached through the shallow /tasks/:id
    # route is a 404 here rather than a broken `project_path(task.taskable)`.
    def project_task!(id)
      current_user.tasks.where(taskable_type: "Project").find(id)
    end

    # `status` is permitted whole, so a value the model refuses is REPORTED (the refused-update
    # tests), never silently dropped. The web's own forms send only `todo` and `done`; `doing` is
    # the desktop client's, and a hand-posted one is stored as the valid state it is.
    def task_params
      params.require(:task).permit(:title, :status, :notes)
    end
  end
end
