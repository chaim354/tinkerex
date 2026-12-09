class Supplier < ApplicationRecord
  belongs_to :user

  # Without these, destroying a supplier locks every row that referenced it against any edit: a
  # dangling id is still present, so the guarded `supplier_belongs_to_user` validation fails on
  # every later save (§14d). Nullify is safe on both sides: `supplier_id` is optional, and on a
  # BomLine it is an annotation, not a target, so clearing it cannot leave the line targetless
  # (unlike `inventory_item_id`; see InventoryItem#release_bom_lines).
  has_many :inventory_items, foreign_key: :supplier_id,
           dependent: :nullify
  has_many :bom_lines, foreign_key: :supplier_id,
           dependent: :nullify

  validates :name, presence: true
end
