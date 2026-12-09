class Bom < ApplicationRecord
  belongs_to :user
  belongs_to :project
  has_many :lines, -> { order(:position, :id) },
           class_name: "BomLine", foreign_key: :bom_id, dependent: :destroy
  # `:nullify`, AND IT IS THE ONLY OPTION THAT WORKS. A release OUTLIVES the BOM it recorded:
  # `bom_revision` is a plain integer copied at release time, so "revision 3 was current" stays
  # true after revision 3 is deleted. `:destroy` would delete published releases as a side effect
  # of tidying a BOM; leaving it off leaves `bom_id` dangling, which structural_orphan_test.rb
  # names as the defect a foreign key would have caught (§14d — every referenced model needs one).
  has_many :releases, foreign_key: :bom_id, dependent: :nullify

  validates :name, presence: true
  validates :revision, numericality: { only_integer: true, greater_than: 0 }
  validate :project_belongs_to_user

  # THE TOTALS OVER THIS BOM'S LINES (Bom::Rollup). The caller passes the lines it has ALREADY
  # loaded with their inventory items: the rollup issues no query, and reading `lines` here would
  # load them again without the items, one more read per stock line.
  def rollup(lines) = Rollup.new(lines)

  private

  def project_belongs_to_user
    unless Project.exists?(id: project_id, user_id: user_id)
      errors.add(:project_id, "must reference your own project")
    end
  end
end
