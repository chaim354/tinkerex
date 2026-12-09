class InventoryTransaction < ApplicationRecord
  # Immutable append-only ledger: no updated_at. Rails sets created_at on create.
  REASONS = %w[consumed restocked adjusted initial].freeze

  # The adjust composer's reasons, and which way each moves the balance: Consumed and Restocked
  # carry the direction and the maker types how many; Adjusted takes a signed correction as typed.
  # "initial" belongs to an item's creation, not the composer.
  #
  # This is the web composer's vocabulary, not a rule about rows. v1's adjust and the BOM's Consume
  # post a signed delta and a reason, and nothing refuses a positive "consumed" row: that would
  # change the wire under the desktop client.
  ADJUST_REASONS = %w[consumed restocked adjusted].freeze
  DIRECTIONS = { "consumed" => -1, "restocked" => 1 }.freeze
  REASON_LABELS = {
    "consumed" => "Consumed", "restocked" => "Restocked", "adjusted" => "Adjusted", "initial" => "Initial stock"
  }.freeze

  # A readable word rather than a raise for a reason with no label, the same fallback
  # Model.print_status_label makes; REASONS and REASON_LABELS name the same four.
  def self.reason_label(reason) = REASON_LABELS.fetch(reason.to_s) { reason.to_s.tr("_", " ").upcase_first }
  def reason_label = self.class.reason_label(reason)

  # The signed delta a composer post means. For a directed reason it is the size of what was typed,
  # signed by the reason ("-3" under Consumed is still three out). For Adjusted it is the typed
  # value as it stands. A non-finite value passes through untouched, so the delta validation
  # refuses it with its own message rather than this method guessing.
  def self.delta_for(reason:, amount:)
    sign = DIRECTIONS[reason.to_s]
    return amount unless sign

    value = BigDecimal(amount.to_s.strip, exception: false)
    return amount unless value&.finite?

    value.abs * sign
  end

  belongs_to :user
  belongs_to :inventory_item
  # A soft reference, deliberately not validated. `project_id` records provenance ("this was for
  # project X"); Project nullifies it on destroy, since the ledger is immutable and a deleted project
  # must not strand a posted row. `optional: true` lets the ledger render a deleted project as "—".
  # Tenancy is a normalisation in apply!, not a validation: a foreign project is dropped there and
  # the stock change still posts (a guarded validation would be §14d's lock). The item page compares
  # owners too, for older rows that still hold a foreign id.
  belongs_to :project, optional: true

  # This model decides what a postable amount is, for every door (web, v1, BOM consume): finite,
  # non-zero, and inside the decimal(12,3) column. `in:` is Range#include?, false for ±Infinity and
  # NaN ("1e400" parses to Infinity). A non-finite row is permanent damage: the ledger is immutable,
  # and rebuild_quantity_cached! would write the Infinity back. The checks see the amount at the
  # column's scale, so "0.0001" is a zero. On create only: before_update must keep answering
  # ReadOnlyRecord rather than a validation error.
  MAX_DELTA = BigDecimal("999999999.999")
  validates :delta, presence: true, on: :create, numericality: {
    other_than: 0, in: -MAX_DELTA..MAX_DELTA,
    message: "must be a non-zero number within ±#{ActiveSupport::NumberHelper.number_to_delimited(MAX_DELTA.to_s("F"))}"
  }
  validates :reason, inclusion: { in: REASONS }

  after_create :apply_to_cached_balance

  # Block edits/deletes of a posted ledger row. Both hooks are unconditional; the destroy one asks
  # nothing about the parent item. Cascades remove rows with `dependent: :delete_all`, which
  # instantiates nothing (see the `dependent:` ordering on User). Rows are removed row-level, never
  # record-level.
  before_update  { raise ActiveRecord::ReadOnlyRecord, "inventory transactions are immutable" }
  before_destroy { raise ActiveRecord::ReadOnlyRecord, "inventory transactions are immutable" }

  # Atomic post: insert the ledger row AND move the item's cached balance in one DB transaction,
  # holding a row lock on the item so concurrent posts can't lose an update. Works on SQLite + PG.
  def self.apply!(item:, user:, delta:, reason: "adjusted", project_id: nil, note: nil)
    transaction do
      locked = InventoryItem.where(id: item.id, user_id: item.user_id).lock.first!   # SELECT ... FOR UPDATE on PG; serialized on SQLite
      # A project that is not the item owner's is dropped, not refused: provenance is optional, so
      # the stock change still posts and names no project.
      project_id = project_id.presence && Project.where(id: project_id, user_id: locked.user_id).pick(:id)
      txn = locked.transactions.create!(
        user: user, delta: delta, reason: reason, project_id: project_id, note: note.presence
      )
      item.reload if item.equal?(locked) == false
      txn
    end
  end

  private

  # Keep quantity_cached == SUM(delta) without re-summing the whole ledger on the hot path:
  # increment by this row's delta. Runs inside apply!'s transaction (and the item is row-locked
  # there); a bare create! (e.g. in tests/seed) still keeps the balance correct.
  def apply_to_cached_balance
    InventoryItem.where(id: inventory_item_id)
                        .update_all([ "quantity_cached = quantity_cached + ?", delta ])
  end
end
