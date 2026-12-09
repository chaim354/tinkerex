class Collection < ApplicationRecord
  belongs_to :user
  has_many :collection_items, -> { order(:position) }, dependent: :destroy
  has_many :items, through: :collection_items

  validates :name, presence: true
end
