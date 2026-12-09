# Maker rows that point at a node the library no longer has: `FileAttachment` rows (a
# project's or a model's Files panel) and a project's or a model's chosen `cover_node_id`.
#
# Also file links, sidebar pins and stack exclusions. Previews are not reaped here: they are
# `Previews::DeadNodeReaper`'s, which follows the same grace rule.
#
# `Library::Reconciler` tombstones rather than destroys, so no `dependent: :destroy` fires; this
# sweep is what removes the rows.
#
# A sweep, not a hook: a node can die by several doors (scan, sync-server delete, device push,
# trash purge), and a hook per door would silently miss the next one. Reading `nodes`, which all
# three backends populate, covers every door.
#
# The panels hide a dead node's tile at once; this destructive half waits out the grace window,
# because a tombstone is an undo away from returning with the same node_id, and destroying inside
# that window turns "restore from Trash" into "re-file it into every project by hand" (CLAUDE.md
# §14d). `Node::Dead` owns that rule.
#
# Not gated on any capability: a dead node is dead on every backend.
#
# A link goes when either end is gone for good: it is a statement about a pair.
module FileAttachment::Reaper
  module_function

  GRACE = Node::Dead::GRACE

  def reap_all!(grace: GRACE, dry_run: false)
    User.find_each.sum do |user|
      reap!(user, grace:, dry_run:)
    rescue StandardError => e
      # One user's failure must not stop the sweep for everyone else.
      Rails.logger.error("FileAttachment::Reaper: user #{user.id} failed: #{e.class}: #{e.message}")
      0
    end
  end

  # -> the number of rows changed (attachments destroyed + covers cleared + links destroyed +
  # pins destroyed + pull-outs destroyed).
  def reap!(user, grace: GRACE, dry_run: false)
    attachments = user.file_attachments.to_a
    links       = user.file_links.to_a
    pins        = user.pins.to_a
    exclusions  = user.stack_exclusions.to_a
    # Projects and models whose cover was chosen. A derived cover is computed from the attachments
    # and needs nothing here. This sweep is the only thing that restores the derived fallback: a
    # dead chosen cover would otherwise paint a spinner forever, and a model has no UI to clear it.
    #
    # `covered` mixes both classes. Every line below is duck-typed on `[:cover_node_id]` and
    # `update_column`; a line that branches on the class or uses something only `Project` has
    # breaks the model half silently.
    covered = user.projects.where.not(cover_node_id: [ nil, "" ]).to_a +
              user.models.where.not(cover_node_id: [ nil, "" ]).to_a
    return 0 if attachments.empty? && covered.empty? && links.empty? && pins.empty? && exclusions.empty?

    nodes  = Node::Dead.index(user, attachments.map(&:node_id) +
                                          covered.map { |p| p[:cover_node_id] } +
                                          links.flat_map { |l| [ l.from_node_id, l.to_node_id ] } +
                                          pins.map(&:node_id) +
                                          exclusions.map(&:node_id))
    cutoff = grace.ago

    doomed = attachments.select { |a| Node::Dead.reapable?(nodes[a.node_id], cutoff) }
    # `p[:cover_node_id]`, not `p.cover_node_id`: the reader falls back to the derived pick, and
    # this sweep is about the column. The `where.not` above is what keeps a blank column out;
    # without it `reapable?(nil, ...)` answers true and an empty column is "cleared" as work done.
    stale_covers = covered.select { |p| Node::Dead.reapable?(nodes[p[:cover_node_id]], cutoff) }
    # Either end, not both (see the class comment).
    dead_links = links.select { |l|
      Node::Dead.reapable?(nodes[l.from_node_id], cutoff) ||
        Node::Dead.reapable?(nodes[l.to_node_id], cutoff)
    }
    dead_pins = pins.select { |p| Node::Dead.reapable?(nodes[p.node_id], cutoff) }
    dead_exclusions = exclusions.select { |e| Node::Dead.reapable?(nodes[e.node_id], cutoff) }
    total = doomed.size + stale_covers.size + dead_links.size + dead_pins.size + dead_exclusions.size
    return total if dry_run

    doomed.each(&:destroy!)
    # update_column, not update!: bumping `updated_at` would reorder the project and model lists
    # (both sort by it) as a side effect of cleaning up a file deleted weeks ago.
    stale_covers.each { |p| p.update_column(:cover_node_id, nil) }
    dead_links.each(&:destroy!)
    dead_pins.each(&:destroy!)
    dead_exclusions.each(&:destroy!)
    total
  end
end
