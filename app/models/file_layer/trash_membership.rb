module FileLayer
  # Which trash entry a tombstone belongs to, and so what a restore brings back, read from
  # `nodes.trash_root_node_id`, the one place it is recorded. Share and s3 only: chunk_remote's
  # trash is the sync server's.
  #
  # `delete` writes the column on every row it moves: the deleted node's id, on itself and on every
  # live row of its subtree. A row already tombstoned keeps what it had: a scan tombstone stays NULL
  # (§14a's two kinds), an older trash entry keeps its own root. So `trash_root_node_id IS NOT NULL`
  # and `deleted AND storage_path IS NULL` are two spellings of one fact, and the adapter suites
  # assert they agree on every row. The NULL path stops `Reconciler#create_or_revive!` reviving a
  # trash row by path; the column is what `undelete` reads.
  #
  # Membership is never inferred from where bytes are: that says nothing about which delete moved
  # them, so a file deleted alone and replaced inside the folder would come back over its
  # replacement.
  #
  # Every recorded root is still in the trash (the suites assert this too). The folder's next delete
  # writes the same root id again, so a member a restore could not bring back must not keep naming
  # the folder, or that delete adopts it and the next restore revives it over a replacement.
  # #release! re-roots what a restore leaves behind.
  #
  # Shared rather than per adapter so the two cannot revive different sets. The bytes stay each
  # adapter's: share renames one directory, s3 copies per object.
  module TrashMembership
    # Whether `node` may be restored as the root of an entry, asked before any byte is touched.
    # Raises, or returns nothing:
    #
    #   NULL               -> NotFound. A scan tombstone, removed outside the app, with nothing in
    #                         `.trash` to bring back.
    #   another node's id  -> UnsupportedOperation while that root is still in the trash: the row
    #                         comes back with its folder (§14a: a refusal is recoverable, a scatter to
    #                         the root is not). A root no longer in the trash leaves the row to answer
    #                         on its own.
    #   a trashed parent   -> UnsupportedOperation, the same sentence: it can only come back into a
    #                         folder that is back. The test is `trash_tombstone?`, not `deleted?`,
    #                         because a scan-tombstoned parent must stay restorable-into (§14a).
    #
    # "In the trash" is the column and the trash shape together, never the column alone: code that
    # predates the column revives a row without clearing it, so a rolled-back image can leave a live
    # folder naming itself, and its members would be refused for good.
    def self.restorable!(user, node)
      root_id = node.trash_root_node_id
      if root_id.nil?
        raise NotFound, "#{node.node_id.inspect} is not in the trash: it was removed outside the app, " \
                        "so there is nothing to restore"
      end
      if root_id != node.node_id && user.nodes.trash_entry_roots.exists?(node_id: root_id)
        raise UnsupportedOperation, "#{node.node_id.inspect}: its folder is in the trash too — restore the folder first"
      end

      parent = user.nodes.find_by(node_id: node.parent_node_id) if node.parent_node_id.present?
      return unless parent&.trash_tombstone?

      raise UnsupportedOperation, "#{node.node_id.inspect}: its folder is in the trash too — restore the folder first"
    end

    # Every row beneath `root` that recorded `root` as its entry, top-down, each with its path
    # beneath `root` built from names along the parent edge, never from storage_path (the delete
    # NULLed it). Root-first order is what a revive needs: a child's path is its parent's plus its
    # name.
    #
    # The walk goes through a row that recorded no entry (a member can sit below a live row or a
    # scan tombstone) and stops at a row of another entry, which went into the trash on its own with
    # everything beneath it.
    def self.members(user, root)
      key = root.node_id
      ids = Subtree.node_ids(user, root.node_id)
      by_parent = user.nodes.where(node_id: ids - [ root.node_id ]).group_by(&:parent_node_id)
      found = []
      seen = Set[root.node_id]
      queue = [ [ root.node_id, nil ] ]
      until queue.empty?
        parent_id, parent_rel = queue.shift
        Array(by_parent[parent_id]).each do |child|
          next unless seen.add?(child.node_id)
          next unless child.trash_root_node_id.nil? || child.trash_root_node_id == key

          rel = parent_rel ? "#{parent_rel}/#{child.name}" : child.name
          found << [ child, rel ] if child.trash_root_node_id == key
          queue << [ child.node_id, rel ]
        end
      end
      found
    end

    # Re-roots what a restore left behind, once its root is back: every member not in `revived`
    # becomes the root of its own entry, or joins its nearest left-behind ancestor's. Its own restore
    # then answers from its own entry (or NotFound if its bytes were lost) instead of being adopted
    # by the folder's next delete. One `update_all` per root.
    #
    # Callers run it whatever the revive did, even when it raised partway, but only once the root is
    # back: a restore that failed earlier leaves the whole entry in the trash for a retry.
    # Deliberately unguarded in those `ensure`s: it is plain UPDATEs that fail only when the database
    # does, and that failure is the one to report.
    def self.release!(user, members, revived)
      roots = {}
      members.each do |row, _|
        next if revived.include?(row.node_id)

        roots[row.node_id] = roots[row.parent_node_id] || row.node_id
      end
      roots.group_by(&:last).each do |root, pairs|
        user.nodes.where(node_id: pairs.map(&:first)).update_all(trash_root_node_id: root)
      end
    end
  end
end
