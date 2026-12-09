module Models
  # Log a print against a model, or delete one. PrintRun's callbacks keep the model's print_status
  # in sync (latest run wins).
  #
  # Every success redirects back, so a print logged from the Library's model strip stays in that
  # folder; with no usable referer it lands on the model page.
  #
  # A refusal re-renders the model page (422) with Details and the composer open, showing the errors
  # and what was typed. From the strip that lands on the model page, the one page that can show it.
  class PrintRunsController < ApplicationController
    include Models::Page

    # POST /models/:model_id/print_runs
    def create
      @model = current_user.models.find_by!(slug: params[:model_id])
      run = @model.print_runs.build(run_params.merge(user: current_user))
      if run.save
        redirect_back_or_to model_path(@model), notice: "Logged a print."
      else
        @model.print_runs.reset
        load_model_stage("details")
        load_model_files
        @print_run_draft = run
        @print_log_open = true
        render "models/show", status: :unprocessable_entity
      end
    end

    # DELETE /print_runs/:id (shallow)
    def destroy
      run = current_user.print_runs.find(params[:id])
      model = run.model
      run.destroy!
      redirect_back_or_to model_path(model), notice: "Deleted the print."
    end

    private

    def run_params
      params.require(:print_run).permit(:printed_on, :printer, :material, :outcome,
                                        :duration_hours, :filament_grams, :notes)
    end
  end
end
