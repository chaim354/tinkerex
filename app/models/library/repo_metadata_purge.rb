module Library
  # Remove nodes already indexed beneath a `.git` directory, keeping the marker itself.
  #
  # Run once at deploy by a migration (db/migrate/*_purge_repo_metadata_nodes.rb): the observers stop
  # descending into `.git`, so the first scan afterwards would see every node beneath one vanish at
  # once. The mass-deletion guard has no floor, so a repo-heavy library would refuse that scan and
  # every scan after it until an operator raised LIBRARY_SCAN_MAX_DELETE_PCT.
  #
  # Idempotent, so it stays callable by hand: a library scanned by the new code before the migration
  # ran needs this, not a raised threshold (docs/guides/DEPLOY.md).
  #
  # Scannable backends only, the same gate Library::ScanJob asks. On chunk_remote the guard never
  # runs, `nodes` is a mirror that destroying rows would make lie (§14a), and `.git` contents are
  # hidden there rather than removed (node.rb).
  #
  # Destroy, not tombstone: these paths will never be observed again, so a tombstone would sit
  # forever as a revivable row. Tombstones go too: both revival routes (#create_or_revive!,
  # #ensure_dirs) key on an exact storage_path no observer will produce again.
  #
  # Resolved by the parent chain, not storage_path: a trash-kind tombstone has a NULL storage_path but
  # an intact parent chain, and a column-only purge would leave those behind.
  #
  # It asks Library::RepoMetadata.internal?, the observers' own question, so the purged set matches
  # exactly what stops being observed; a local name comparison would be a third spelling free to
  # drift.
  module RepoMetadataPurge
    # A cap on the ancestor walk: `parent_node_id` has no foreign key, so a cycle is representable and
    # an uncapped walk would loop forever inside a deploy. 64 is far past any real library depth.
    #
    # A truncated walk is not "the safe direction": it drops the top of the path, so a marker among the
    # dropped segments answers false and leaves a ghost beneath it. Nothing that deep exists, which is
    # why the cap is set here, not because truncation is harmless.
    MAX_ANCESTOR_WALK = 64

    # Ids per destroy statement. The decision pass holds ids, not rows, so memory stays bounded.
    DESTROY_BATCH = 500

    # `declined` stops an operator reading "destroyed 0" as "nothing to do" on the wrong deployment.
    #
    # `reason` carries the sentence and the caller must not compose its own: the two ways to decline
    # mean opposite things (chunk_remote declining is correct; no configured backend means the purge did
    # not happen), and a caller asking FileLayer again would re-raise the error the gate rescued. nil on
    # a run that did the work.
    Result = Data.define(:destroyed, :skipped, :declined, :reason)

    # Spelled `call` because a migration runs it by that name, and migrations are never rewritten.
    def self.call
      refusal = decline_reason
      return Result.new(destroyed: 0, skipped: [], declined: true, reason: refusal) if refusal

      cache = {}
      keep = Set.new
      skipped = pin_referenced(cache, keep)

      # Decide, then apply. Destroying inside the sweep removes rows the walk still needs: a node whose
      # ancestor was already destroyed has no chain left, answers false, and survives as a live orphan
      # beneath a marker, which trips the very guard this exists to protect.
      doomed = []
      Node.find_each do |node|
        doomed << node.id if beneath_marker?(node, cache) && !keep.include?(key(node))
      end

      doomed.each_slice(DESTROY_BATCH) { |ids| Node.where(id: ids).destroy_all }
      Result.new(destroyed: doomed.size, skipped:, declined: false, reason: nil)
    end

    # Why this run must not proceed, or nil. One ask of FileLayer.current is both the gate and the
    # sentence (see Result).
    #
    # A backend that cannot be constructed is not a scannable one: an environment with no library (a
    # clean clone running `db:prepare`) has indexed nothing beneath a `.git` and declines.
    #
    # A separate method so the rescue cannot reach the sweep: around the destroy pass it would turn a
    # real breakage into a reported success.
    #
    # LibraryBackendCheck::Error only, never StandardError or KeyError. An unknown LIBRARY_BACKEND still
    # raises ArgumentError, as a misconfigured deployment should (§14a).
    def self.decline_reason
      adapter = FileLayer.current
      return if adapter.capabilities.scannable?

      # Worded exactly as docs/guides/DEPLOY.md records it: an operator matches this line against the doc.
      "#{adapter.class} is not a scannable backend, so nothing here indexed the contents of a " \
        ".git and nothing scans them away"
    rescue LibraryBackendCheck::Error => e
      "no library backend is configured here, so there is no catalog to purge (#{e.message})"
    end
    private_class_method :decline_reason

    # A node something else points at is reported and skipped, never destroyed: destroying it silently
    # orphans the reference.
    #
    # Three pointers: `file_attachments.node_id` and both `cover_node_id` columns. A destroyed cover is
    # the worse case, because Node::Dead.reapable? is true for a nil node and the cover is cleared with
    # no grace window.
    #
    # Its ancestors are kept with it: destroying them would leave the skipped node unresolvable, and
    # the next run would stop reporting it.
    #
    # Driven from the references, which are few, rather than a per-node check, which would be a query
    # per node beneath every marker.
    def self.pin_referenced(cache, keep)
      referenced.filter_map do |user_id, node_id|
        node = Node.find_by(user_id:, node_id:)
        next if node.nil? || !beneath_marker?(node, cache)

        keep << key(node)
        ancestors(node, cache).each { |a| keep << key(a) if beneath_marker?(a, cache) }
        node
      end
    end
    private_class_method :pin_referenced

    # Every (user_id, node_id) the maker layer points at, deduplicated.
    def self.referenced
      (FileAttachment.distinct.pluck(:user_id, :node_id) +
        Project.where.not(cover_node_id: nil).distinct.pluck(:user_id, :cover_node_id) +
        Model.where.not(cover_node_id: nil).distinct.pluck(:user_id, :cover_node_id)).uniq
    end
    private_class_method :referenced

    # Is this node strictly beneath a `.git` directory? Asked of a rebuilt path (see the header).
    def self.beneath_marker?(node, cache)
      RepoMetadata.internal?(path_for(node, cache))
    end
    private_class_method :beneath_marker?

    # The node's path, rebuilt by walking parent_node_id. A root that is itself a node adds a leading
    # segment, which does not change internal?'s answer. A walk stopped by the cap does; see
    # MAX_ANCESTOR_WALK.
    def self.path_for(node, cache)
      ancestors(node, cache).reverse.map(&:name).push(node.name).join("/")
    end
    private_class_method :path_for

    # The chain above `node`, nearest first.
    def self.ancestors(node, cache)
      out = []
      id = node.parent_node_id
      MAX_ANCESTOR_WALK.times do
        break if id.nil?

        parent = lookup(cache, node.user_id, id)
        break if parent.nil?

        out << parent
        id = parent.parent_node_id
      end
      out
    end
    private_class_method :ancestors

    # The cache is local to one #call, never module state: a memo that outlived the call would answer a
    # second run from rows the first destroyed, and a marker renamed in between would still read as
    # `.git`, destroying files beneath no marker at all.
    def self.lookup(cache, user_id, node_id)
      key = [ user_id, node_id ]
      return cache[key] if cache.key?(key)

      cache[key] = Node.select(:node_id, :name, :kind, :parent_node_id, :user_id)
                       .find_by(user_id:, node_id:)
    end
    private_class_method :lookup

    def self.key(node) = [ node.user_id, node.node_id ]
    private_class_method :key
  end
end
