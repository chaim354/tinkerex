# A file pulled out of its version stack, to be shown alone. Node::VersionStacks sets these aside
# before it groups, so a stack of two with one pulled out is no stack at all.
#
# Keyed by `node_id`, never by name or path: a move or rename keeps a node's id (§14b), so a
# pulled-out file stays out. A tombstoned file's row waits, so restoring the file restores the
# pull-out; FileAttachment::Reaper removes it only once the node is reapable (Node::Dead).
class StackExclusion < ApplicationRecord
  belongs_to :user

  validates :node_id, presence: true, uniqueness: { scope: :user_id }
  validate :a_live_file_of_this_user, on: :create

  # Idempotent: pulling out a file already out answers its row. Raises RecordInvalid for a node
  # that is not a live file of this user.
  def self.pull_out!(user, node_id)
    user.stack_exclusions.find_or_create_by!(node_id: node_id.to_s)
  rescue ActiveRecord::RecordNotUnique
    # Two requests raced past the uniqueness check; the unique index chose one.
    user.stack_exclusions.find_by!(node_id: node_id.to_s)
  end

  # Idempotent: true when a row was removed, false when the file was never pulled out.
  def self.put_back!(user, node_id)
    user.stack_exclusions.where(node_id: node_id.to_s).delete_all.positive?
  end

  private

  def a_live_file_of_this_user
    return if node_id.blank? || user.nil?
    return if user.nodes.present.exists?(node_id:, kind: "file")

    errors.add(:base, "That file isn't in your library.")
  end
end
