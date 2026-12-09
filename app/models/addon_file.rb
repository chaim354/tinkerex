# The tie between an AddonState and one library node it produced, carrying the file's `role`
# (currently only "output") so the addon and UI know what each file in the bundle is. `role` earns
# its place the moment an addon emits a second FORMAT; it is not for metadata — the "parameters"
# role was removed 2026-07-29 because `AddonState#data` already records the params and nothing ever
# read the file back.
class AddonFile < ApplicationRecord
  belongs_to :addon_state

  validates :node_id, presence: true
  validates :role, presence: true

  # { node_id => AddonState } for the nodes an addon of this user produced (AddonFile::Origin).
  def self.origins_for(user:, node_ids:) = Origin.for(user:, node_ids:)

  # The addon page that opens `state`, as {url:, title:}, or nil (AddonFile::Origin.link_for).
  def self.origin_link_for(state, addons:) = Origin.link_for(state, addons:)
end
