module Previews
  # Reaps previews whose node no longer exists. The `(user_id, node_id, kind)` unique index cannot
  # reach these: a dead node's row is the only row for that node, so there is no duplicate to
  # collapse.
  #
  # It is a periodic sweep rather than a write-time hook on purpose: `Reconciler` tombstones rather
  # than destroys, so no `dependent:` callback would fire, and an association from `Node` to
  # `Preview` would point the file layer at the maker layer.
  #
  # When a row may go, including the tombstone grace window, lives in `Node::Dead`, shared with
  # `FileAttachment::Reaper` so the two reapers cannot disagree. The shared window is the
  # conservative one: reaping a preview costs a re-render, reaping an attachment costs the user's
  # own filing.
  module DeadNodeReaper
    module_function

    GRACE = Node::Dead::GRACE

    def reap_all!(grace: GRACE, dry_run: false)
      User.find_each.sum do |user|
        reap!(user, grace:, dry_run:)
      rescue StandardError => e
        # One user's failure must not stop the sweep for everyone else.
        Rails.logger.error("DeadNodeReaper: user #{user.id} failed: #{e.class}: #{e.message}")
        0
      end
    end

    def reap!(user, grace: GRACE, dry_run: false)
      previews = user.previews.to_a
      return 0 if previews.empty?

      # Every node the previews name, live or tombstoned. See Node::Dead.index for why `present`
      # would be wrong here.
      nodes = Node::Dead.index(user, previews.map(&:node_id))
      cutoff = grace.ago

      doomed = previews.select { |p| Node::Dead.reapable?(nodes[p.node_id], cutoff) }
      return doomed.size if dry_run

      doomed.each do |p|
        p.asset.purge if p.asset.attached?
        p.destroy!
      end
      doomed.size
    end
  end
end
