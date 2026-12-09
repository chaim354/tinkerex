class CollectionItem < ApplicationRecord
  belongs_to :user
  belongs_to :collection
  belongs_to :item

  validates :item_id, uniqueness: { scope: :collection_id }
end
