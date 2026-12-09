# When a row pointing at a node may be destroyed. One definition, shared by the preview and
# attachment reapers, so the two cannot answer differently (CLAUDE.md §14d).
#
# The question is revivability:
#
#   * No node row at all -> reapable immediately. Every way back (the Reconciler's revive-by-path,
#     `undelete`) needs the tombstone row, so that node_id can never return.
#   * A tombstone -> spared until `grace` has passed. Undoing a deletion returns the same node_id,
#     which attachments, BOM links and tags are keyed on; reaping inside the window turns an undo
#     into permanent loss of everything the file was filed under. Dated from the node's
#     `updated_at` (when it was tombstoned), never the maker row's.
#
# `GRACE` matches `LIBRARY_TRASH_DAYS`'s default but is deliberately not read from it: that
# setting is share-only, and treats 0 as "keep forever", which would invert dangerously here.
module Node::Dead
  module_function

  GRACE = 30.days

  # nil node -> gone for good, reap. Live node -> never. Tombstone -> only once its undo window
  # has closed.
  def reapable?(node, cutoff)
    return true  if node.nil?
    return false unless node.deleted?

    node.updated_at < cutoff
  end

  # The nodes a set of node_ids resolves to, live or tombstoned, keyed by node_id. `nodes`, not
  # `nodes.present`: filtering tombstones out would reap every one with no grace at all.
  def index(user, node_ids)
    user.nodes.where(node_id: node_ids).index_by(&:node_id)
  end
end
