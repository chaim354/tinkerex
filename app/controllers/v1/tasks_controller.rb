module V1
  class TasksController < V1::BaseController
    def index
      tasks = current_user.tasks.order(:position, :created_at)
      tasks = tasks.open if ActiveModel::Type::Boolean.new.cast(params[:open])
      render json: { tasks: tasks.map { |t| task_json(t) } }
    end

    def show
      render json: task_json(current_user.tasks.find(params[:id]))
    end

    def create
      task = current_user.tasks.create!(task_params)
      render json: task_json(task), status: :created
    end

    def update
      task = current_user.tasks.find(params[:id])
      task.update!(task_params)
      render json: task_json(task)
    end

    def destroy
      current_user.tasks.find(params[:id]).destroy!
      head :no_content
    end

    private

    def task_params
      permitted = params.require(:task).permit(:title, :notes, :status, :position, :taskable_type, :taskable_id)
      # An installed desktop client still names a task's owner the way it was spelled while the
      # models sat in a Maker namespace ("Maker::Item"). Accept that spelling; answer with "Item".
      type = permitted[:taskable_type]
      permitted[:taskable_type] = type.delete_prefix("Maker::") if type.is_a?(String)
      permitted
    end

    def task_json(t)
      { id: t.id, title: t.title, notes: t.notes, status: t.status, position: t.position,
        completed_at: t.completed_at, taskable_type: t.taskable_type, taskable_id: t.taskable_id,
        created_at: t.created_at, updated_at: t.updated_at }
    end
  end
end
