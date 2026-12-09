module Tools
  # The Material estimate, a built-in tool: add flat files, give each a quantity, pick a sheet, and
  # read how many sheets they need, the total area, and a drawing of each sheet.
  #
  # Stateless: the parts list rides in the form as hidden fields, so every request rebuilds the
  # estimate (Material::Estimate) and nothing is saved. Under Turbo a request streams the results
  # always and the parts list only when the list changed; replacing it on a quantity edit would take
  # the box being typed in away from under the cursor. Uploads have their own controller
  # (MaterialMeasurementsController) for their rate limit.
  class MaterialsController < ApplicationController
    include MaterialEstimateForm

    def show
      @estimate = Material::Estimate.new(parts: [], stock: Material::Estimate::DEFAULT_STOCK)
      @projects = projects
    end

    def create
      estimate = submitted_estimate
      changed = false
      if params[:remove].present?
        estimate = estimate.without(Integer(params[:remove].to_s, 10, exception: false))
        changed = true
      end
      library_additions.each do |added|
        estimate = estimate.adding(added.parts, notes: added.notes)
        changed = true
      end
      render_estimate(estimate, parts_changed: changed)
    end

    private

    def library_additions
      sources = Material::Sources
      [
        project_addition(sources),
        (sources.folder(current_user, params[:add_folder_id]) if params[:add_folder_id].present?),
        (sources.file(current_user, params[:add_file_id]) if params[:add_file_id].present?)
      ].compact
    end

    # A folder chosen inside the project replaces the whole project; adding both would count its
    # files twice. It needs no check that it sits inside the project, since any folder of the user's
    # own library is already addable. Without JavaScript the field stays empty and the project adds whole.
    def project_addition(sources)
      if params[:add_project_folder_id].present?
        sources.folder(current_user, params[:add_project_folder_id])
      elsif params[:add_project_id].present?
        sources.project(current_user, params[:add_project_id])
      end
    end
  end
end
