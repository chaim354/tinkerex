module V1
  module Maker
    class InventoryItemsController < V1::BaseController
      include V1::Maker::InventoryItemJson

      def index
        items = current_user.maker_inventory_items.order(:name)
        items = items.where(category: params[:category]) if params[:category].present?
        items = items.where(location_id: params[:location_id]) if params[:location_id].present?
        render json: { inventory_items: items.map { |i| item_json(i) } }
      end

      def show
        render json: item_json(current_user.maker_inventory_items.find(params[:id]), full: true)
      end

      def create
        item = current_user.maker_inventory_items.new(item_params)
        item.save!
        render json: item_json(item, full: true), status: :created
      end

      def update
        item = current_user.maker_inventory_items.find(params[:id])
        item.update!(item_params)
        render json: item_json(item, full: true)
      end

      def destroy
        current_user.maker_inventory_items.find(params[:id]).destroy!
        head :no_content
      end

      private

      def item_params
        params.require(:inventory_item).permit(
          :name, :part_number, :category, :unit, :min_quantity, :unit_cost,
          :location_id, :supplier_id, :notes
        )
      end
    end
  end
end
