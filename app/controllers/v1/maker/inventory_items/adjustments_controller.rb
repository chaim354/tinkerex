module V1
  module Maker
    module InventoryItems
      class AdjustmentsController < V1::BaseController
        include V1::Maker::InventoryItemJson

        # POST /v1/maker/inventory_items/:id/adjust { delta, reason, project_id?, note? }
        def create
          item = current_user.maker_inventory_items.find(params[:id])
          ::Maker::InventoryTransaction.apply!(
            item: item, user: current_user,
            delta: params.require(:delta), reason: params.fetch(:reason, "adjusted"),
            project_id: params[:project_id], note: params[:note]
          )
          render json: item_json(item.reload, full: true), status: :created
        end
      end
    end
  end
end
