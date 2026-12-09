module V1
  module InventoryItems
    class LowStockItemsController < V1::BaseController
      include V1::InventoryItemJson

      # GET /v1/inventory_items/low_stock
      def index
        items = current_user.inventory_items.low_stock.order(:name)
        render json: { inventory_items: items.map { |i| item_json(i) } }
      end
    end
  end
end
