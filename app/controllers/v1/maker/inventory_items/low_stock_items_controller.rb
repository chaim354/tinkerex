module V1
  module Maker
    module InventoryItems
      class LowStockItemsController < V1::BaseController
        include V1::Maker::InventoryItemJson

        # GET /v1/maker/inventory_items/low_stock
        def index
          items = current_user.maker_inventory_items.low_stock.order(:name)
          render json: { inventory_items: items.map { |i| item_json(i) } }
        end
      end
    end
  end
end
