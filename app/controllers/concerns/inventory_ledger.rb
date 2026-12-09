# An inventory item's page and its ledger, shared by the item page and the adjustment door, which
# re-renders the page on a refusal.
module InventoryLedger
  extend ActiveSupport::Concern

  LEDGER_CAP = 200

  included do
    # The "−8" / "+50" sign for the flash and the ledger's Change column, with a real minus sign
    # (U+2212), not a hyphen. A helper_method so one place decides the glyph.
    helper_method :signed
  end

  private

  # The item page's ledger: newest first, capped, with the balance after each row.
  def load_ledger
    ledger_scope = @item.transactions.reorder(created_at: :desc, id: :desc)
    @ledger_total = ledger_scope.count
    @ledger = ledger_scope.includes(:project).limit(LEDGER_CAP).to_a
    # The balance after each row, walking back from the cached balance: the newest row's is the
    # balance now, and each older row's is the next-newer's minus that newer delta. In Ruby, no query
    # per row.
    running = @item.quantity_cached
    @balances = @ledger.each_with_object({}) { |t, h| h[t.id] = running; running -= t.delta }
    @projects = current_user.projects.where.not(status: "archived").order(:name).pluck(:name, :id)
  end

  # 404 for a foreign or nonexistent id, never another user's data (§14d).
  def find_item
    @item = current_user.inventory_items.find(params[:id])
  end

  def signed(delta)
    (delta.negative? ? "−" : "+") + quantity(delta.abs)
  end

  def quantity(value) = helpers.inventory_quantity(value)
end
