module InventoryItems
  class AdjustmentsController < ApplicationController
    include InventoryLedger

    before_action :find_item

    # POST /inventory/:id/adjust: the ledger's door from the web. What a postable row is (amount,
    # reason, project) is InventoryTransaction's to decide, for every door alike.
    #
    # The reason gives the direction: the composer sends how many and why, and
    # InventoryTransaction.delta_for signs it, so "Consumed 3" takes three away. Only ADJUST_REASONS
    # come through here; "initial" belongs to creation.
    #
    # A refusal re-renders the page (422) with the errors and what was typed. The view sets each
    # value from @adjust explicitly: a scoped form_with would otherwise read an ivar of its own name.
    def create
      form = params.require(:transaction)
      @adjust = { amount: form[:amount].to_s, reason: form[:reason].to_s.presence || "adjusted",
                  project_id: form[:project_id].to_s, note: form[:note].to_s }
      unless InventoryTransaction::ADJUST_REASONS.include?(@adjust[:reason])
        @adjust_errors = [ "Choose a reason: Consumed, Restocked or Adjusted." ]
        return refuse_adjust
      end

      delta = InventoryTransaction.delta_for(reason: @adjust[:reason], amount: @adjust[:amount])
      txn = InventoryTransaction.apply!(item: @item, user: current_user, delta:, reason: @adjust[:reason],
                                               project_id: @adjust[:project_id], note: @adjust[:note])
      redirect_to inventory_item_path(@item), notice: adjust_notice(txn)
    rescue ActiveRecord::RecordInvalid => e
      # Named by the field the maker typed into ("Amount ..."), never the column ("Delta").
      @adjust_errors = e.record.errors.map { |err| err.attribute == :delta ? "Amount #{err.message}" : err.full_message }
      refuse_adjust
    end

    private

    def refuse_adjust
      load_ledger
      render "inventory_items/show", status: :unprocessable_entity
    end

    # Verb first, the reason's own word, and the balance it left: "Consumed 3 each. 7 each on hand."
    def adjust_notice(txn)
      what = if txn.reason == "adjusted"
        "Adjusted by #{signed(txn.delta)} #{@item.unit}."
      else
        "#{txn.reason_label} #{quantity(txn.delta.abs)} #{@item.unit}."
      end
      "#{what} #{quantity(@item.quantity_cached)} #{@item.unit} on hand."
    end
  end
end
