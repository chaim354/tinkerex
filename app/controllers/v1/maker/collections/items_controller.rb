module V1
  module Maker
    module Collections
      class ItemsController < V1::BaseController
        # GET /v1/maker/collections/:id/items
        def index
          c = current_user.maker_collections.find(params[:id])
          render json: { items: c.items.map { |i| { id: i.id, title: i.title, item_type: i.item_type } } }
        end

        # POST /v1/maker/collections/:id/items { item_id }
        def create
          c = current_user.maker_collections.find(params[:id])
          item = current_user.maker_items.find(params.require(:item_id))
          c.collection_items.find_or_create_by!(user: current_user, item: item)
          head :created
        end

        # DELETE /v1/maker/collections/:id/items/:item_id
        def destroy
          c = current_user.maker_collections.find(params[:id])
          c.collection_items.where(item_id: params[:item_id]).destroy_all
          head :no_content
        end
      end
    end
  end
end
