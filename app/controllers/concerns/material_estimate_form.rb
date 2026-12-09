# The Material estimate's stateless form, read and answered — shared by Tools::MaterialsController
# (the page, a re-figure, a library addition) and Tools::MaterialMeasurementsController (an upload).
# Every request rebuilds the estimate from what it sent; see Tools::MaterialsController for why.
module MaterialEstimateForm
  PART_FIELDS = %i[name node_id page width height qty reason].freeze
  STOCK_FIELDS = %i[sheet_width sheet_height gap unit rotate].freeze

  private

  def submitted_estimate
    Maker::Material::Estimate.from_params(parts: params.permit(parts: PART_FIELDS).to_h["parts"],
                                          stock: params.permit(*STOCK_FIELDS).to_h)
  end

  # The templates are named in full because a measurement answers from
  # Tools::MaterialMeasurementsController, whose own view prefix holds none.
  def render_estimate(estimate, parts_changed:, status: :ok)
    @estimate = estimate
    @parts_changed = parts_changed
    @projects = projects
    respond_to do |format|
      format.turbo_stream { render "tools/materials/update", status: }
      format.html { render "tools/materials/show", status: }
    end
  end

  # The "Add a project" menu's options, each `[name, id, attributes]`. A project whose library folder
  # is live carries it as `data-folder-id`, which is what the chooser opens inside. A project with no
  # folder, or one whose folder is in the Trash, carries none and adds whole at once, as before:
  # a chooser opened on a dead folder would list nothing.
  def projects
    rows = current_user.maker_projects.where.not(status: "archived").order(:name).pluck(:name, :id, :folder_node_id)
    live = current_user.nodes.present.where(kind: "dir", node_id: rows.filter_map(&:last)).pluck(:node_id).to_set
    rows.map do |name, id, folder_id|
      [ name, id, (live.include?(folder_id) ? { "data-folder-id" => folder_id } : {}) ]
    end
  end
end
