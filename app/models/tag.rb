class Tag < ApplicationRecord
  belongs_to :user
  has_many :taggings, dependent: :destroy

  normalizes :name, with: ->(n) { n.to_s.strip.downcase }
  validates :name, presence: true, uniqueness: { scope: :user_id }
end
