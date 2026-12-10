class InventoryItem < ApplicationRecord
  # Not an enum, here or on BomLine: a unit is a label, not a state, and its scope would be `each`.
  UNITS = %w[each g kg m mm cm ml l pack roll sheet other].freeze

  belongs_to :user
  belongs_to :location, optional: true
  belongs_to :supplier, optional: true
  # `:delete_all` is load-bearing, not a performance choice: `InventoryTransaction`'s
  # `before_destroy` raises unconditionally, so `:destroy` would make every `item.destroy` raise.
  has_many :transactions, -> { order(created_at: :asc, id: :asc) },
           class_name: "InventoryTransaction", foreign_key: :inventory_item_id,
           dependent: :delete_all
  # No `dependent:` here on purpose: `release_bom_lines` gives each line a target before the
  # pointer is dropped, and that order matters. `dependent: :nullify` would be wrong.
  has_many :bom_lines, foreign_key: :inventory_item_id
  include Taggable

  before_destroy :release_bom_lines

  validates :name, presence: true
  validates :unit, inclusion: { in: UNITS }
  validates :quantity_cached, :min_quantity, numericality: true
  validate :location_belongs_to_user, if: -> { location_id.present? }
  validate :supplier_belongs_to_user, if: -> { supplier_id.present? }

  # Low stock means at or below a minimum the maker set, and a minimum of 0 (the column default)
  # is none set; otherwise every new item would read "Low". An item exactly at its minimum is low.
  # The scope and the predicate are the one definition every surface reads; keep them alike.
  scope :low_stock, -> { where("min_quantity > 0 AND quantity_cached <= min_quantity") }

  def low_stock? = min_quantity.positive? && quantity_cached <= min_quantity

  # Recompute the denormalized balance from the immutable ledger (drift repair / migration).
  def rebuild_quantity_cached!
    total = transactions.sum(:delta)
    update_column(:quantity_cached, total)
    total
  end

  private

  # A BOM line whose inventory item is destroyed survives as a free-text line (CLAUDE.md §14d).
  # Nullifying would leave it with no target, so `exactly_one_target` would refuse every later
  # save; destroying it would delete what the project needs because of a change to the shelf.
  #
  # The item's name goes into `part_name`, leaving a valid, editable line. It must run before the
  # pointer is dropped, because the name belongs to the row about to disappear.
  def release_bom_lines
    mine = bom_lines.where(user_id: user_id)
    # Every statement runs through `mine`, scoped to this item's owner, because it writes this
    # user's item name, unit and supplier into a row; on someone else's row that would be a
    # disclosure. (Supplier/Location's unscoped `:nullify` only clears a pointer.)
    #
    # Only lines that would otherwise have no target are converted. Blank is checked beside NULL,
    # and both arms are reachable: the API persists `part_name: ""` beside an inventory item, and
    # `exactly_one_target` asks `present?`. A nil-only filter would leave that line targetless.
    #
    # The ids are captured once: after `part_name` is written, the `[nil, ""]` clause would no
    # longer match, and the two writes below would silently depend on their order.
    converting = mine.where(node_id: [ nil, "" ], part_name: [ nil, "" ]).ids

    if converting.any?
      lines = BomLine.where(id: converting)
      # The supplier rides along, so the free-text line stays orderable. Each qualifier matters:
      #   * only onto converted lines; a design-file line renders no supplier.
      #   * never over a supplier the line already names; that is the user's own annotation.
      #   * only if the supplier still exists and is ours. Copying a dangling `supplier_id` would
      #     make the rescued line fail `supplier_belongs_to_user` on every save. `exists?(id: nil)`
      #     is false, which also covers an item with no supplier.
      # `part_number` is not carried: `bom_lines` has no column for it.
      if Supplier.exists?(id: supplier_id, user_id: user_id)
        lines.where(supplier_id: nil)
             .update_all(supplier_id: supplier_id, updated_at: Time.current)
      end
      # The unit goes with the name. A stock line reads its item's unit (BomLine#unit); once the
      # pointer is dropped it reads its own column, which nothing kept in step. Only converted
      # lines take it, because only they were reading the item's unit.
      lines.update_all(part_name: name, unit:, updated_at: Time.current)
    end

    mine.update_all(inventory_item_id: nil, updated_at: Time.current)
  end

  def location_belongs_to_user
    unless Location.exists?(id: location_id, user_id: user_id)
      errors.add(:location_id, "must reference your own location")
    end
  end

  def supplier_belongs_to_user
    unless Supplier.exists?(id: supplier_id, user_id: user_id)
      errors.add(:supplier_id, "must reference your own supplier")
    end
  end
end
