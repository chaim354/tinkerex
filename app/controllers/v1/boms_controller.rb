module V1
  class BomsController < V1::BaseController
    include V1::BomJson

    def index
      project = current_user.projects.find(params[:project_id])
      render json: { boms: project.boms.order(:revision).map { |b| bom_json(b) } }
    end

    def create
      project = current_user.projects.find(params[:project_id])
      bom = project.boms.new(bom_params.merge(user: current_user))
      bom.save!
      render json: bom_json(bom), status: :created
    end

    def show
      render json: bom_json(current_user.boms.find(params[:id]), full: true)
    end

    def update
      bom = current_user.boms.find(params[:id])
      bom.update!(bom_params)
      render json: bom_json(bom, full: true)
    end

    def destroy
      current_user.boms.find(params[:id]).destroy!
      head :no_content
    end

    private

    # An absent `bom` key creates a defaulted BOM (a BOM needs no attributes, so `require` outright
    # would refuse a fine request). An explicit `null` is a malformed body: `fetch`'s default fires
    # only on absence, so the `||` sends it to `require`, which answers 400 like every sibling
    # endpoint, never a 500 from `nil.permit`.
    #
    # Known gap: `{"bom": ""}` and `{"bom": []}` still raise NoMethodError here. Closing it needs a
    # type check (`is_a?(ActionController::Parameters)`), not a truthiness one.
    def bom_params
      (params.fetch(:bom, {}) || params.require(:bom)).permit(:name, :revision)
    end
  end
end
