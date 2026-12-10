class BuildLogEntry < ApplicationRecord
  belongs_to :user
  belongs_to :project

  has_rich_text :body
  include TextOnlyRichText

  ENTRY_TYPES = %w[note milestone].freeze

  has_many :file_attachments, -> { order(:position) },
           as: :attachable, dependent: :destroy

  before_validation :ensure_logged_at, on: :create

  validates :body, presence: true
  enum :entry_type, ENTRY_TYPES.index_with(&:itself), validate: true
  validates :logged_at, presence: true

  private

  def ensure_logged_at
    self.logged_at ||= Time.current
  end
end
