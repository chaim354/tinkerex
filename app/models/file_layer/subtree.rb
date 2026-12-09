module FileLayer
  # Every node at or beneath a directory, walked by the parent edge.
  #
  # Shared rather than per adapter because share and s3 must tombstone exactly the same set, and a
  # second copy of the walk is a second chance to tombstone a subset. A live node left pointing into
  # `.trash` is §14b's skip-list wedge: no observation can ever pair it, and the mass-deletion guard
  # then refuses every scan after it, silently.
  #
  # By `parent_node_id`, never by `storage_path` prefix: `move` rewrites only the moved node's row,
  # so a moved directory's descendants keep a stale path until a scan pairs them, and a prefix walk
  # would miss exactly those.
  #
  # Tombstones are included, because a live row can sit beneath a tombstoned directory and must
  # still be reached. Which returned rows a delete moves is the adapters' call (they narrow to
  # `present` rows); which rows a restore brings back is `nodes.trash_root_node_id`
  # (FileLayer::TrashMembership). Narrow the consumers, never this walk.
  module Subtree
    # A cap on depth, not size. Nothing forbids a `parent_node_id` cycle, and without the cap the
    # walk never returns and holds a Puma thread until timeout.
    MAX_DEPTH = 64

    # Returns the node ids, root first. Iterative rather than a recursive CTE so it runs unchanged on
    # SQLite and Postgres (§14e): one query per level, whatever the width.
    def self.node_ids(user, root_node_id)
      root = root_node_id.to_s
      return [] if root.blank?

      ids = [ root ]
      seen = { root => true }
      frontier = ids
      MAX_DEPTH.times do
        break if frontier.empty?

        # Scoped to the user, so a foreign row naming one of these as its parent cannot pull another
        # tenant's node into a delete.
        frontier = user.nodes.where(parent_node_id: frontier).pluck(:node_id)
        # `seen` stops a cycle where it closes and keeps a diamond from being visited twice.
        frontier = frontier.reject { |id| seen[id] }
        frontier.each { |id| seen[id] = true }
        ids.concat(frontier)
      end
      ids
    end
  end
end
