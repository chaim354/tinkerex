# The desktop client's catalog. Broader than Model on purpose: an Item is any maker artefact
# (electronics, a LightBurn job, a CAD part) where a Model is a 3D-print model. They are not
# duplicates awaiting a merge; their vocabularies do not fit inside one another.
#
# Nothing in the web layer reads this class. Its only consumer is the desktop app's Library tab
# over the v1 API (tinkerex-client `sync-client/src/maker.rs`), so removing V1::ItemsController or
# the collections controller is a wire deprecation with a client release behind it, never a
# deletion here. Re-grep the client before assuming it has moved on.
class Item < ApplicationRecord
  belongs_to :user

  ITEM_TYPES = %w[model_3d cad lightburn electronics other].freeze

  # How the physical thing was obtained. Not named after its column because Model's `origin`
  # column answers a different question (which door wrote the row, Model::ROW_ORIGINS).
  ACQUISITION_ORIGINS = %w[self_made downloaded modified].freeze

  has_many :file_attachments, -> { order(:position) },
           as: :attachable, dependent: :destroy
  has_many :taggings, as: :taggable, dependent: :destroy
  has_many :collection_items, dependent: :destroy
  has_many :tags, through: :taggings
  # §14d: without a `dependent:`, a dangling taskable_id makes `Task#taskable_belongs_to_owner`
  # refuse every later save of that task. `:nullify`, not `:destroy`: an ownerless task is valid,
  # and destroying it would delete the user's to-do along with the item it mentioned.
  has_many :tasks, as: :taskable, dependent: :nullify

  validates :title, presence: true
  enum :item_type, ITEM_TYPES.index_with(&:itself), validate: true
  enum :origin, ACQUISITION_ORIGINS.index_with(&:itself), validate: true

  scope :of_type, ->(t) { where(item_type: t) if t.present? }
  scope :favorited, -> { where(favorited: true) }
end
