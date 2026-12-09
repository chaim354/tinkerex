# A calculator result saved onto a project: the expression the modal evaluated, the number it
# showed and its unit, under a label the maker chose ("Shelf depth").
#
# The server stores what the browser computed and never re-evaluates it. The engine is
# lib/calc.js, browser-only, and a second evaluator here would be a second definition of what
# `1/4in` means. So `result` and `unit` are validated for shape (a finite number, a unit the
# engine can produce), not recomputed.
class Calculation < ApplicationRecord
  # The panel has no pagination, so a project holds at most this many. It also stands in for a
  # rate limit on a write door a person drives by hand.
  CAP = 100
  LABEL_MAX = 120
  EXPRESSION_MAX = 500
  # The nearest 1/16 or 1/32 inch the modal offers for an inch result. NULL is decimal.
  INCH_FRACTIONS = [ 16, 32 ].freeze
  # Every unit lib/calc.js can answer with: a length, its square or cube, an inverse, degrees, or
  # nothing. Anything else did not come from the modal.
  LENGTHS = %w[mm cm m in ft].freeze
  UNITS = ([ "", "°" ] + LENGTHS.flat_map { |u| [ u, "#{u}²", "#{u}³", "1/#{u}", "1/#{u}²", "1/#{u}³" ] }).freeze

  belongs_to :user
  belongs_to :project

  normalizes :label, with: ->(s) { s.to_s.squish }
  normalizes :expression, with: ->(s) { s.to_s.strip }
  normalizes :unit, with: ->(s) { s.to_s.strip }

  validates :label, presence: { message: "can't be blank — name it, like “Shelf depth”" },
                    length: { maximum: LABEL_MAX }
  validates :expression, presence: true, length: { maximum: EXPRESSION_MAX }
  validates :result, numericality: true
  validates :unit, inclusion: { in: UNITS, message: "isn't one the calculator uses" }
  validates :inch_fraction, inclusion: { in: INCH_FRACTIONS }, allow_nil: true
  validate :finite_result
  validate :fraction_only_for_inches
  validate :project_belongs_to_user
  validate :under_the_cap, on: :create

  # Oldest first, the order a maker worked them out in.
  scope :ordered, -> { order(:created_at, :id) }

  private

  # `numericality` accepts Infinity and NaN (both are Floats), and neither is anything the panel
  # could show.
  def finite_result
    errors.add(:result, "must be a finite number") if result.is_a?(Float) && !result.finite?
  end

  def fraction_only_for_inches
    errors.add(:inch_fraction, "applies to an inch result only") if inch_fraction && unit != "in"
  end

  # CLAUDE.md §14d. Unconditional, not `if: project_id.present?`: `project_id` is NOT NULL with no
  # other target, and a project's `dependent: :destroy` takes its calculations with it, so no row
  # can be locked by a pointer that later went missing.
  def project_belongs_to_user
    return if Project.exists?(id: project_id, user_id: user_id)

    errors.add(:project_id, "must reference your own project")
  end

  def under_the_cap
    return if project_id.nil? || Calculation.where(project_id:).count < CAP

    errors.add(:base, "A project holds #{CAP} saved calculations. Delete one first.")
  end
end
