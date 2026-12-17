# A shelf is a folder inside every project, `Projects/<project>/<name>/`, where the intake sweep
# files whatever FilingRule rows name it. Its `name` is that folder name and joins the rules by
# string. Rows are made on read by Shelf::Catalog.ensure! (User#ensure_default_shelves!). Not the
# model catalog's shelves (Model::Intake::SHELVES).
class Shelf < ApplicationRecord
  belongs_to :user

  normalizes :name, with: ->(n) { n.to_s.strip.downcase }

  validates :name, presence: true, uniqueness: { scope: :user_id }
  validate :name_is_a_folder_name

  # `other` is where an extension with no shelf files, so it cannot be removed.
  def fallback? = name == Shelf::Catalog::FALLBACK

  private

  def name_is_a_folder_name
    return if name.blank?
    return if FilingRule.plain_segment?(name)

    errors.add(:name, "isn't allowed - #{name.inspect} can't be a folder name")
  end
end
