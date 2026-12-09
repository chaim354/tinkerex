class BomLine < ApplicationRecord
  UNITS = InventoryItem::UNITS

  belongs_to :user
  belongs_to :bom
  belongs_to :inventory_item, optional: true
  belongs_to :supplier, optional: true

  before_validation :store_item_unit

  validates :quantity, numericality: { greater_than: 0 }
  validates :unit, inclusion: { in: UNITS }
  validate  :exactly_one_target
  validate  :inventory_item_belongs_to_user, if: -> { inventory_item_id.present? }
  validate  :supplier_belongs_to_user,       if: -> { supplier_id.present? }

  # A stock line is counted in its item's unit, read from the item. Consume takes `quantity` off
  # the item's balance, and the short check and cost estimate compare it with the item's figures,
  # so a stock line has no unit of its own; a stored copy would go stale when the item's unit
  # changes. Overriding the generated reader puts every reader (both BOM tables, the public CSV,
  # the v1 JSON) on the item.
  #
  # The column still answers for every other line, and for a stock line that loses its item, which
  # is why InventoryItem#release_bom_lines writes the item's unit into it beside the name. It is not
  # otherwise kept in step with the item, because nothing reads it while the item exists.
  #
  # "Stock" is `target_kind`, so the lines answered from the item here are exactly the lines
  # `release_bom_lines` converts: a release changes no line's unit. A dangling id resolves to no
  # item and falls through to the column, so no rule here can lock a row (§14d).
  def unit
    stock_item&.unit || self[:unit]
  end

  # Which of the three target shapes this line uses (nil if none/invalid).
  def target_kind
    kinds = []
    kinds << :inventory_item if inventory_item_id.present?
    kinds << :design_file    if node_id.present?
    kinds << :free_text      if part_name.present?
    kinds.one? ? kinds.first : nil
  end

  # Resolve the line's target for the roll-up view (one hash per line).
  def resolved_target
    case target_kind
    when :inventory_item
      item = inventory_item
      { kind: :inventory_item,
        inventory_item: item && {
          id: item.id, name: item.name, part_number: item.part_number,
          unit: item.unit, quantity_cached: item.quantity_cached
        } }
    when :design_file
      { kind: :design_file, node_id: node_id }
    when :free_text
      { kind: :free_text, part_name: part_name,
        supplier_id: supplier_id, supplier_name: supplier&.name }
    else
      { kind: nil }
    end
  end

  private

  def stock_item = (inventory_item if target_kind == :inventory_item)

  # The column stays a valid unit on a stock line too. `validates :unit` asks the reader above, so
  # it checks the item's unit and would store whatever was sent beside it unseen. The column is
  # read again once the line stops being a stock line (a v1 PATCH retargeting it sends no unit), and
  # a stray value would then refuse that save. So a unit sent for a stock line is replaced with the
  # item's, never refused, at every door.
  def store_item_unit
    self[:unit] = stock_item.unit if stock_item
  end

  def exactly_one_target
    count = [ inventory_item_id.present?, node_id.present?, part_name.present? ].count(true)
    unless count == 1
      errors.add(:base,
        "a line must link exactly one of: inventory item, design file, or free-text part")
    end
  end

  def inventory_item_belongs_to_user
    unless InventoryItem.exists?(id: inventory_item_id, user_id: user_id)
      errors.add(:inventory_item_id, "must reference your own inventory item")
    end
  end

  def supplier_belongs_to_user
    unless Supplier.exists?(id: supplier_id, user_id: user_id)
      errors.add(:supplier_id, "must reference your own supplier")
    end
  end
end
