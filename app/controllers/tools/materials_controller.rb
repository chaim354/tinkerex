module Tools
  # THE MATERIAL ESTIMATE (2026-11-22; spec docs/superpowers/specs/2026-11-22-material-estimate-design.md),
  # a BUILT-IN tool with a page of its own: add flat files, give each a quantity, pick a sheet, and
  # read how many sheets they need, the total area, and a drawing of each sheet.
  #
  # STATELESS. The parts list rides in the form as hidden fields (tools/materials/_parts), so every
  # request rebuilds the estimate from what it sent (Maker::Material::Estimate) and nothing is saved.
  # Under Turbo a request answers with streams for the two regions it changed: the results always,
  # the parts list only when the list itself changed (an add, an upload, a remove) — replacing it on
  # a quantity edit would take the box being typed in away from under the cursor. Without
  # JavaScript the same request renders the whole page.
  #
  # UPLOADS HAVE THEIR OWN CONTROLLER (Tools::MaterialMeasurementsController) so they carry their own
  # rate limit. The form both read and answer lives in MaterialEstimateForm.
  class MaterialsController < ApplicationController
    include MaterialEstimateForm

    def show
      @estimate = Maker::Material::Estimate.new(parts: [], stock: Maker::Material::Estimate::DEFAULT_STOCK)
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
      sources = Maker::Material::Sources
      [
        project_addition(sources),
        (sources.folder(current_user, params[:add_folder_id]) if params[:add_folder_id].present?),
        (sources.file(current_user, params[:add_file_id]) if params[:add_file_id].present?)
      ].compact
    end

    # A FOLDER INSIDE THE PROJECT, WHEN ONE WAS CHOSEN, INSTEAD OF THE WHOLE PROJECT (2026-11-23, the
    # owner's call). Picking a project opens the folder chooser inside its library folder
    # (material_estimate_controller.js#addProject): Choose at the top adds the whole project as it
    # always has, and a subfolder chosen there arrives here as `add_project_folder_id` beside the
    # project's own id, which it REPLACES — adding both would count the folder's files twice. The
    # folder is looked up from the user like any other (Sources.folder), so it needs no check that it
    # sits inside the project: a folder anywhere in the user's own library is already addable through
    # "Add a folder…". Without JavaScript the field stays empty and the project adds whole.
    def project_addition(sources)
      if params[:add_project_folder_id].present?
        sources.folder(current_user, params[:add_project_folder_id])
      elsif params[:add_project_id].present?
        sources.project(current_user, params[:add_project_id])
      end
    end
  end
end
