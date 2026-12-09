class Bom < ApplicationRecord
  belongs_to :user
  belongs_to :project
  has_many :lines, -> { order(:position, :id) },
           class_name: "BomLine", foreign_key: :bom_id, dependent: :destroy
  # `:nullify` is the only option that works. A release outlives the BOM it recorded
  # (`bom_revision` is a plain integer copied at release time): `:destroy` would delete published
  # releases as a side effect of tidying a BOM, and no `dependent:` leaves `bom_id` dangling
  # (CLAUDE.md §14d: every referenced model needs one).
  has_many :releases, foreign_key: :bom_id, dependent: :nullify

  validates :name, presence: true
  validates :revision, numericality: { only_integer: true, greater_than: 0 }
  validate :project_belongs_to_user

  # The caller passes lines it has already loaded with their inventory items: reading `lines` here
  # would load them again without the items, one more read per stock line.
  def rollup(lines) = Rollup.new(lines)

  private

  def project_belongs_to_user
    unless Project.exists?(id: project_id, user_id: user_id)
      errors.add(:project_id, "must reference your own project")
    end
  end
end
