module V1
  module Maker
    # AN INVENTORY ITEM'S JSON, the one shape every door that answers with an item renders:
    # V1::Maker::InventoryItemsController, InventoryItems::AdjustmentsController and
    # InventoryItems::LowStockItemsController.
    module InventoryItemJson
      private

      def item_json(item, full: false)
        base = {
          id: item.id, name: item.name, part_number: item.part_number, category: item.category,
          unit: item.unit, quantity_cached: item.quantity_cached, min_quantity: item.min_quantity,
          location_id: item.location_id, supplier_id: item.supplier_id,
          updated_at: item.updated_at
        }
        return base unless full
        base.merge(unit_cost: item.unit_cost, notes: item.notes, created_at: item.created_at)
      end
    end
  end
end
