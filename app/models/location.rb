class Location < ApplicationRecord
  belongs_to :user
  belongs_to :parent, class_name: "Location", optional: true
  has_many :children, class_name: "Location", foreign_key: :parent_id,
           dependent: :nullify
  # Without this, a deleted location leaves its items' `location_id` dangling, and
  # `InventoryItem#location_belongs_to_user` (which runs whenever the id is present) then refuses
  # every later save of those items.
  has_many :inventory_items, foreign_key: :location_id,
           dependent: :nullify

  validates :name, presence: true
  validate :parent_belongs_to_user, if: -> { parent_id.present? }
  # A location cannot sit inside itself: the ring would loop every "in X" walk. The edit page
  # offers no such choice; this refuses a crafted request.
  validate :parent_is_not_inside_this, if: -> { parent_id.present? && persisted? }

  private

  def parent_is_not_inside_this
    seen = Set.new
    current = parent_id
    while current && seen.add?(current)
      return errors.add(:parent_id, "cannot be this location or one inside it") if current == id

      current = Location.where(id: current, user_id: user_id).pick(:parent_id)
    end
  end

  def parent_belongs_to_user
    unless Location.exists?(id: parent_id, user_id: user_id)
      errors.add(:parent_id, "must reference your own location")
    end
  end
end
