# An inventory item's page and its ledger, shared by the two controllers that render it:
# InventoryItemsController (#show, and the item lookup for its member actions) and
# InventoryItems::AdjustmentsController (#create, which re-renders the page on a refusal).
module InventoryLedger
  extend ActiveSupport::Concern

  LEDGER_CAP = 200

  included do
    # The "−8" / "+50" sign used both in the flash and in the ledger's Change column — a real minus
    # sign (U+2212), matching the ledger, not a hyphen. helper_method so the view can call it too:
    # ONE place decides the glyph, not one in the controller's flash string and a second in the view.
    helper_method :signed
  end

  private

  # The item page's ledger: newest first, capped, with the balance after each row.
  def load_ledger
    ledger_scope = @item.transactions.reorder(created_at: :desc, id: :desc)
    @ledger_total = ledger_scope.count
    @ledger = ledger_scope.includes(:project).limit(LEDGER_CAP).to_a
    # THE BALANCE AFTER EACH ROW, walking back from the cached balance: the newest row's balance is
    # the balance now; each older row's is the next-newer's minus that newer delta. In Ruby, no
    # per-row query — @ledger is already loaded above.
    running = @item.quantity_cached
    @balances = @ledger.each_with_object({}) { |t, h| h[t.id] = running; running -= t.delta }
    @projects = current_user.maker_projects.where.not(status: "archived").order(:name).pluck(:name, :id)
  end

  # 404 for a foreign or nonexistent id, never another user's data — current_user-scoped find,
  # the same pattern every other web controller in this app uses (§14d).
  def find_item
    @item = current_user.maker_inventory_items.find(params[:id])
  end

  def signed(delta)
    (delta.negative? ? "−" : "+") + quantity(delta.abs)
  end

  def quantity(value) = helpers.inventory_quantity(value)
end
