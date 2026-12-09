module Projects
  # Free-form project spreadsheets. Backend-neutral: sheets are app-database rows, so nothing here
  # touches the file layer or is capability-gated, and every action behaves the same on every backend.
  class SheetsController < ApplicationController
    before_action :set_sheet, only: %i[show update destroy]

    def create
      project = current_user.projects.find_by!(slug: params[:project_id])
      next_pos = (project.sheets.maximum(:position) || -1) + 1
      sheet = project.sheets.create!(
        user: current_user,
        name: params.dig(:sheet, :name).presence || "Sheet #{project.sheets.count + 1}",
        position: next_pos,
        data: Sheet.blank_data
      )
      redirect_to sheet_path(sheet), notice: "Added the sheet “#{sheet.name}”."
    end

    def show
      respond_to do |format|
        format.html
        format.csv do
          send_data @sheet.to_csv, type: "text/csv",
                    filename: "#{@sheet.name.parameterize.presence || 'sheet'}.csv",
                    disposition: "attachment"
        end
      end
    end

    # Two callers, one action: the grid's debounced JSON autosave (sends `data`) and the rename form
    # (sends `name`), told apart by format.
    #
    # The rescue is required: an over-limit blob raises RecordInvalid, which for the autosave would be
    # a 500 the debounced fetch shows as nothing, a save failing silently while the user types. The
    # JSON branch answers 422 with the message so the status indicator can show it.
    def update
      @sheet.update!(sheet_params)
      respond_to do |format|
        format.json { render json: { status: "ok", updated_at: @sheet.updated_at } }
        format.html { redirect_to sheet_path(@sheet), notice: "Renamed the sheet to “#{@sheet.name}”." }
      end
    rescue ActiveRecord::RecordInvalid => e
      respond_to do |format|
        format.json { render json: { status: "error", error: e.record.errors.full_messages.to_sentence },
                             status: :unprocessable_entity }
        format.html { redirect_to sheet_path(@sheet), alert: e.record.errors.full_messages.to_sentence }
      end
    end

    def destroy
      project = @sheet.project
      name = @sheet.name
      @sheet.destroy!
      redirect_to project_path(project), notice: "Deleted the sheet “#{name}”."
    end

    private

    def set_sheet
      @sheet = current_user.sheets.find(params[:id])
    end

    # `data` is an arbitrary nested structure the grid round-trips, so it is permitted whole; Sheet's
    # readers are what defend the render against a malformed blob.
    def sheet_params
      params.require(:sheet).permit(:name, :position, data: {})
    end
  end
end
