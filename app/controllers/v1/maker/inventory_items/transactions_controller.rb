module V1
  module Maker
    module InventoryItems
      class TransactionsController < V1::BaseController
        # GET /v1/maker/inventory_items/:id/transactions
        def index
          item = current_user.maker_inventory_items.find(params[:id])
          ledger = item.transactions.reorder(created_at: :desc, id: :desc)
          render json: { transactions: ledger.map { |t| txn_json(t) } }
        end

        private

        def txn_json(t)
          { id: t.id, delta: t.delta, reason: t.reason, project_id: t.project_id,
            note: t.note, created_at: t.created_at }
        end
      end
    end
  end
end
