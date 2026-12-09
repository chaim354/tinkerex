module V1
  module InventoryItems
    class AdjustmentsController < V1::BaseController
      include V1::InventoryItemJson

      # POST /v1/inventory_items/:id/adjust { delta, reason, project_id?, note? }
      def create
        item = current_user.inventory_items.find(params[:id])
        ::InventoryTransaction.apply!(
          item: item, user: current_user,
          delta: params.require(:delta), reason: params.fetch(:reason, "adjusted"),
          project_id: params[:project_id], note: params[:note]
        )
        render json: item_json(item.reload, full: true), status: :created
      end
    end
  end
end
