module InventoryItems
  class AdjustmentsController < ApplicationController
    include InventoryLedger

    before_action :find_item

    # POST /inventory/:id/adjust — the ledger's one door from the web. WHAT A POSTABLE ROW IS (a
    # finite, non-zero amount that fits the column, a known reason, a project of the item owner's own
    # or none) is Maker::InventoryTransaction's to decide, for this door, InventoryItemsController's
    # initial quantity, v1's adjust and BOM consume alike.
    #
    # THE REASON GIVES THE DIRECTION (UX audit 2026-11-01, E4): the composer sends how many and why,
    # and Maker::InventoryTransaction.delta_for signs it, so "Consumed 3" takes three away where it
    # used to add them. Only ADJUST_REASONS come through here; "initial" belongs to creation.
    #
    # A REFUSAL RE-RENDERS THE PAGE (422) WITH THE COMPOSER'S ERRORS AND WHAT WAS TYPED, never a
    # redirect with an alert that drops it (B3). @adjust carries the typed values to the view, which
    # sets each one explicitly: a scoped form_with would otherwise read them from an ivar of its own name.
    def create
      form = params.require(:transaction)
      @adjust = { amount: form[:amount].to_s, reason: form[:reason].to_s.presence || "adjusted",
                  project_id: form[:project_id].to_s, note: form[:note].to_s }
      unless Maker::InventoryTransaction::ADJUST_REASONS.include?(@adjust[:reason])
        @adjust_errors = [ "Choose a reason: Consumed, Restocked or Adjusted." ]
        return refuse_adjust
      end

      delta = Maker::InventoryTransaction.delta_for(reason: @adjust[:reason], amount: @adjust[:amount])
      txn = Maker::InventoryTransaction.apply!(item: @item, user: current_user, delta:, reason: @adjust[:reason],
                                               project_id: @adjust[:project_id], note: @adjust[:note])
      redirect_to inventory_item_path(@item), notice: adjust_notice(txn)
    rescue ActiveRecord::RecordInvalid => e
      # The model names its column; the composer names its field. Same message, the word the maker
      # typed into ("Amount must be a non-zero number…"), never "Delta".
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
