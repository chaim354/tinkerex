# A model's own page, plus import, edit and destroy. The list is a Library view
# (Files::ModelsController). `create` writes folders only, never bytes: the importer uploads
# files through the /files endpoints (§15).
class ModelsController < ApplicationController
  before_action :set_model, only: %i[show edit update destroy]

  # The page's assembly, shared with the print log's refusal so that door can re-render this page.
  include Models::Page

  # /models is the Library's 3D models view (Files::ModelsController#index). Permanent, keeping the
  # filters a bookmark or "See all" link carries; anything else in the query is dropped.
  def index
    filters = request.query_parameters.slice(*Files::ModelsController::FILTERS).select { |_, value| value.is_a?(String) }
    redirect_to files_models_path(filters),
                status: :moved_permanently
  end

  # Every model's own page: its files on the left, a pane on the right (models/_stage).
  def show
    load_model_stage(params[:file])
    # The print log's composer opens when asked to (`?log=1`, Recent's "Log a print").
    @print_log_open = params[:log].present?
    # A frame request is the pane alone, without the tree walk; the list outside the frame keeps its
    # scroll. A template, not a partial: the frame layout's real <head> lets Turbo record the
    # promoted visit, without which Back breaks (layouts/_head).
    return render(:pane) if turbo_frame_request_id == "model_stage"

    load_model_files
  end

  # GET /models/new — the import form (the importer Stimulus controller drives it).
  def new
    @model = current_user.models.new
  end

  # POST /models (JSON only) — import step 1: create the record + ensure Models/<slug> and every
  # requested subfolder, returning a folder map the browser uploads each file into.
  #
  # `params[:title]`, not `params.require(:title)`: require raises ParameterMissing on a blank
  # string, which becomes a 400 the rescue below never sees. Letting the model's presence
  # validation raise RecordInvalid gives one path, 422 for blank or missing.
  def create
    @model = current_user.models.new(title: params[:title], source_url: params[:source_url])
    @model.save!
    render json: {
      slug: @model.slug,
      model_url: model_path(@model),
      attach_url: model_attachments_path(@model),
      port_writable: capabilities.port_writable?,
      folder_map: ensure_folders(@model, Array(params[:dirs]))
    }, status: :created
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: e.record.errors.full_messages.to_sentence }, status: :unprocessable_entity
  rescue ActiveRecord::RecordNotUnique
    render json: { error: "That name was just taken — try again." }, status: :unprocessable_entity
  end

  def edit; end

  def update
    if @model.update(model_params)
      redirect_to model_path(@model), notice: "Saved #{@model.title}."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  # An auto model is dismissed, not destroyed: Model::Intake recreates any auto row whose node still
  # holds a model file, so the dismissed row is the memory (docs/invariants/model-intake.md).
  # Nothing recreates an imported model, so it is destroyed, catalog entry only: its files stay.
  def destroy
    if @model.auto?
      @model.update!(dismissed_at: Time.current)
      redirect_to files_models_path,
                  notice: "Removed #{@model.title} from the catalog. It won't be re-added by the next scan."
    else
      @model.destroy!
      redirect_to files_models_path, notice: "Deleted #{@model.title}."
    end
  end

  # An unreachable library while ensuring folders: 503, not a 500 or a false "gone".
  rescue_from FileLayer::FetchError do
    respond_to do |format|
      format.html { redirect_to files_models_path, alert: "Couldn't reach your library. Try again." }
      format.any  { render json: { error: "fetch_error" }, status: :service_unavailable }
    end
  end

  # ensure_folders filters bad segments first, but other port ops can raise NotFound too; never a 500.
  rescue_from FileLayer::NotFound do
    respond_to do |format|
      format.html { redirect_to files_models_path, alert: "That location isn't valid." }
      format.any  { render json: { error: "invalid_path" }, status: :unprocessable_entity }
    end
  end

  private

  def set_model
    @model = current_user.models.find_by!(slug: params[:id])
  end

  def model_params
    params.require(:model).permit(:title, :source_url, :designer, :license, :notes, :print_status, :tag_list)
  end

  # { "" => <Models/slug node>, "sub/dir" => <node>, ... }. Always includes the model root.
  def ensure_folders(model, dirs)
    root = model.ensure_library_folder!(current_user)
    map = { "" => root.node_id }
    dirs.select { |d| d.is_a?(String) }.reject(&:blank?).uniq.each do |rel|
      segs = rel.split("/").reject(&:blank?)
      # Skip traversal and any dot-prefixed segment: ".trash" and ".maker-tmp-*" are reserved, and
      # creating them would wedge the share/s3 scan (§14b). Files under a skipped dir fall back to
      # the model root in the importer, so nothing is lost.
      next if segs.empty? || segs.any? { |s| s.start_with?(".") }
      map[rel] = current_user.ensure_library_path!([ "Models", model.slug, *segs ]).node_id
    end
    map
  end
end
