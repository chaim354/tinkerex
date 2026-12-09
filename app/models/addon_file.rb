# The tie between an AddonState and one library node it produced, carrying the file's `role`
# (currently only "output"). `role` is for telling output formats apart, not for metadata:
# `AddonState#data` already records the params.
class AddonFile < ApplicationRecord
  belongs_to :addon_state

  validates :node_id, presence: true
  validates :role, presence: true

  # { node_id => AddonState } for the nodes an addon of this user produced (AddonFile::Origin).
  def self.origins_for(user:, node_ids:) = Origin.for(user:, node_ids:)

  # The addon page that opens `state`, as {url:, title:}, or nil (AddonFile::Origin.link_for).
  def self.origin_link_for(state, addons:) = Origin.link_for(state, addons:)
end
