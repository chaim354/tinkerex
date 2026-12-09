# What a taggable thing shares: the polymorphic edge onto Tag, the comma-separated `tag_list` the
# forms edit, and the deferred apply that makes it safe on a new, unsaved record. A tag name is
# whatever Tag normalizes (stripped, downcased), unique per user, find-or-created on write.
#
# Item is deliberately not included: it carries its own taggings/tags associations, driven by the
# v1 API's TaggingsController rather than a form field.
module Taggable
  extend ActiveSupport::Concern

  included do
    has_many :taggings, as: :taggable, dependent: :destroy
    has_many :tags, through: :taggings
    after_save :apply_pending_tag_list

    # Rows wearing the tag named here, normalized the way Tag stores it; an unused name is an empty
    # set, not an error.
    scope :tagged_with, ->(name) {
      joins(:tags).where(tags: { name: name.to_s.strip.downcase })
    }
  end

  def tag_list = tags.map(&:name).sort.join(", ")

  # Not an endless method: Ruby cannot define a setter that way (SyntaxError).
  def tag_list=(str)
    @tag_list_pending = str
  end

  private

  def apply_pending_tag_list
    return unless defined?(@tag_list_pending)
    names = @tag_list_pending.to_s.split(",").map { |n| n.strip.downcase }.reject(&:blank?).uniq
    wanted = names.map { |n| user.tags.find_or_create_by!(name: n) }
    transaction do
      taggings.where.not(tag_id: wanted.map(&:id)).destroy_all
      wanted.each { |t| taggings.find_or_create_by!(user: user, tag: t) }
    end
    remove_instance_variable(:@tag_list_pending)
  end
end
