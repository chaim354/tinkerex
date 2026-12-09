module Projects
  # Project tasks: an ordered checklist grouped by status. Create is nested; update/destroy are
  # shallow. `taskable` is the project (polymorphic), matching Task's contract.
  #
  # Every action answers twice, and the client chooses: turbo_stream replaces the tasks panel only;
  # html redirects, and is the real no-JS path, not a courtesy. The panel is re-rendered server-side
  # rather than patched in JavaScript, so the grouping, counts and buttons live only in the partial.
  class TasksController < ApplicationController
    include Projects::PanelReturn

    def create
      project = current_user.projects.find_by!(slug: params[:project_id])
      next_pos = (project.tasks.maximum(:position) || -1) + 1
      task = project.tasks.new(task_params.merge(user: current_user, position: next_pos))
      if task.save
        # The composer stays open after an add, so the next task can be typed straight away.
        render_tasks(project, notice: "Added the task “#{task.title}”.", composer_open: true)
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
          "Moved “#{task.title}” to #{task.status.capitalize}."
        else
          "Saved the task “#{task.title}”."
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
      render_tasks(project, notice: "Deleted the task “#{title}”.")
    end

    private

    # The one responder. `@project`/`@tasks` are ivars so the partial is the same one
    # ProjectsController#show renders, not a second locals-taking copy that could drift.
    #
    # An alert is `@task_error`, not `flash.now[:alert]`: the stream replaces only the panel, so a
    # flash would be drawn by nothing. The partial shows it inside the open composer with the refused
    # title still in the field. A notice is drawn by re-rendering the layout's flash stack, replaced by
    # class because the stack has no id and is not this controller's markup. The html branch uses a
    # real flash, because there the layout is re-rendered.
    def render_tasks(project, notice: nil, alert: nil, draft: nil, composer_open: false)
      respond_to do |format|
        format.turbo_stream do
          @project = project
          @tasks = project.tasks.order(:position, :created_at).to_a
          @task_error = alert
          @task_draft = draft
          @task_composer_open = composer_open
          streams = [ turbo_stream.replace("project-tasks", partial: "projects/tasks") ]
          if notice
            flash.now[:notice] = notice
            streams << turbo_stream.replace_all(".flash-stack", partial: "layouts/flash")
          end
          render turbo_stream: streams
        end
        # Without JavaScript a refused task returns with its panel opened (Projects::PanelReturn).
        format.html { redirect_to (alert ? project_panel_path(project, "tasks") : project_path(project)), notice:, alert: }
      end
    end

    # Project tasks only. An Item-scoped or unscoped task reached through the shallow /tasks/:id
    # route is a 404 here rather than a broken `project_path(task.taskable)`.
    def project_task!(id)
      current_user.tasks.where(taskable_type: "Project").find(id)
    end

    def task_params
      params.require(:task).permit(:title, :status, :notes)
    end
  end
end
