# A file pulled out of its version stack, to be shown alone. Node::VersionStacks sets these aside
# before it groups, so a stack of two with one pulled out is no stack at all.
#
# Keyed by `node_id`, never by name or path: a move or rename keeps a node's id (§14b), so a
# pulled-out file stays out. A tombstoned file's row waits, so restoring the file restores the
# pull-out; FileAttachment::Reaper removes it only once the node is reapable (Node::Dead).
#
# Rows are made and removed by their owner: User#pull_out_of_stack! and User#put_back_in_stack!.
class StackExclusion < ApplicationRecord
  belongs_to :user

  validates :node_id, presence: true, uniqueness: { scope: :user_id }
  validate :a_live_file_of_this_user, on: :create

  private

  def a_live_file_of_this_user
    return if node_id.blank? || user.nil?
    return if user.nodes.present.exists?(node_id:, kind: "file")

    errors.add(:base, "That file isn't in your library.")
  end
end
