module V1
  class CollectionsController < V1::BaseController
    def index
      render json: { collections: current_user.collections.order(:name).map { |c| collection_json(c) } }
    end

    def create
      c = current_user.collections.create!(params.require(:collection).permit(:name, :description))
      render json: collection_json(c), status: :created
    end

    def update
      c = current_user.collections.find(params[:id])
      c.update!(params.require(:collection).permit(:name, :description))
      render json: collection_json(c)
    end

    def destroy
      current_user.collections.find(params[:id]).destroy!
      head :no_content
    end

    private

    def collection_json(c)
      { id: c.id, name: c.name, description: c.description,
        item_count: c.collection_items.count, updated_at: c.updated_at }
    end
  end
end
