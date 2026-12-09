module Library
  # Turns "what is in the store now" into creates / updates / moves / tombstones on `nodes`.
  #
  # The matching order is the product promise; each step exists because the one before cannot
  # answer the case:
  #
  #   1. live path match  — the same path is the same file
  #   2. move-pair by (content_hash, size) — recovers a rename or a move
  #   3. revive a tombstone at the path — a file restored where a deleted one was
  #   4. create           — genuinely new
  #
  # A rename that loses its node_id orphans every attachment, BOM link, tag and preview pointing at
  # the file. Step 2 must come before step 3: in a `b.stl -> a.stl` move where a.stl was itself
  # deleted, the move (which has a live node_id to keep) must beat the tombstone at a.stl.
  #
  # The observers observe; this decides. That split lets the algorithm be tested without a filesystem
  # (inject `reader:`).
  #
  # Identity is computed lazily (only for files the (mtime, size) skip says changed), because on a
  # share it costs a read of the bytes. An observer that gets identity free (S3's ETag) passes it in
  # the Observation, and then this class uses it verbatim and never reads.
  #
  # This writes `nodes` directly, with no changelog entry: share and s3 have no devices and no
  # changelog readers.
  #
  # No transaction: a pass may hash a huge tree, and a transaction would hold a connection and
  # snapshot open for hours. A pass is idempotent, so a crash mid-pass is repaired by the next pass.
  # Per-row `update!` is the only atomicity a node needs.
  #
  # Nested objects each answer one question: Identity (content_hash and the skip), MovePlan (step 2)
  # and MassDeletionGuard (may this pass tombstone that many?). Everything that writes stays here,
  # because every write keeps #live in step.
  class Reconciler
    # How much of the observable library one pass may tombstone before the input is assumed to be a
    # lie rather than the user's intent.
    DEFAULT_MAX_DELETE_PCT = 20

    # One row of #live. Immutable: a row is replaced by #write! or #tombstone!, never re-stamped in
    # place, so nothing else can change what #live says. Data also refuses a missing key.
    LiveRow = Data.define(:id, :node_id, :kind, :name, :mtime, :size, :content_hash,
                          :parent_node_id) do
      def self.from(node)
        new(id: node.id, node_id: node.node_id, kind: node.kind, name: node.name, mtime: node.mtime,
            size: node.size, content_hash: node.content_hash, parent_node_id: node.parent_node_id)
      end
    end

    # `root` is where a rel_path resolves to real bytes; `reader` replaces reading them (tests). One is
    # required. The root is passed in, never read from FileLayer.current, which may not have one.
    #
    # `unreadable_dirs` is required, never defaulted to []: a pass may only tombstone on absence where
    # it actually looked, and a forgotten argument would tombstone every file under an unreadable
    # directory. `unreadable_dirs: []` is a claim that the walk was complete and must be made out loud.
    #
    # `max_delete_pct` overrides the mass-deletion threshold, so a small test fixture can opt out of
    # the guard visibly (100 = never refuse). Production passes nil, the deployment's setting.
    def initialize(user, observations:, unreadable_dirs:, max_delete_pct: nil,
                   root: nil, reader: nil)
      raise ArgumentError, "a root: or a reader: is required" if root.nil? && reader.nil?
      @user = user
      @observations = observations
      @unreadable_dirs = unreadable_dirs
      @guard = MassDeletionGuard.new(unreadable_dirs:, max_delete_pct:)
      @identity = Identity.new(root: root && Pathname.new(root).expand_path, reader:)
    end

    # The live file nodes these observations do not account for: the upper bound of what this pass
    # would tombstone, before move-pairing rescues the renames among them.
    #
    # Pure and public, and the one definition of the missing set, so nothing can make #call act on a
    # different set than the one it was computed from. The guard must not read this number; it reads
    # the post-pairing count (#call).
    def vanished_paths
      observed = @observations.reject(&:dir).map(&:rel_path).to_set
      observable_live_paths.reject { |p| observed.include?(p) }
    end

    def call
      dirs, files = @observations.partition(&:dir)

      # Both read the memoized observable set, before any write, so the guard's numerator and
      # denominator come from one snapshot.
      #
      # `vanished` is the upper bound: it still holds every renamed file's old path. Only `doomed` below,
      # what pairing could not explain, is the tombstone set, and it is the only number the guard may
      # read. Counting vanished paths would refuse the very reorganization the pairing exists for (§14b).
      vanished         = vanished_paths
      observable_count = observable_live_paths.size

      ensure_dirs(dirs)
      unmatched = match_live_paths(files)                                      # 1
      moves, doomed, leftovers = plan_moves(vanished_nodes(vanished), unmatched) # 2 (decide)

      # The guard sits here: after pairing has settled which vanished files merely moved, and before the
      # first destructive write.
      #
      # Step 1 and ensure_dirs have already written, which is safe: they only write for paths this pass
      # observed (a kind-collision tombstone rests on positive evidence, and is revivable). On an
      # unmounted NAS they receive empty lists and write nothing before the raise.
      guard_mass_deletion!(doomed.size, observable_count)

      apply_moves!(moves)                                      # 2 (apply)
      # The doomed nodes are already loaded, so tombstoning them costs no SELECT.
      doomed.each { |node| tombstone!(node.storage_path, node) }
      leftovers.each do |o, hash|                                # 3 & 4
        enqueue_thumbnail(create_or_revive!(o, hash), hash)
      end
      tombstone_vanished_dirs(dirs)
      # nil on purpose: callers read #unreadable_dirs off the observer instead.
      nil
    end

    private

    # `doomed_count` is the post-pairing count (Reconciler::MassDeletionGuard).
    def guard_mass_deletion!(doomed_count, observable_count) =
      @guard.check!(doomed_count, observable_count)

    # Live file paths this pass could actually see. An unreadable directory's subtree is absent only
    # because we could not look, so it is excluded here, from both sides of the guard and from what
    # #call may tombstone. One definition, or the guard approves a pass that deletes files it never
    # counted.
    #
    # Memoized so the guard's numerator and denominator are literally one snapshot (there is no
    # transaction). A Reconciler is single-use, so caching the pre-write tree is safe.
    def observable_live_paths
      @observable_live_paths ||=
        @unreadable_dirs.empty? ? live_file_paths : live_file_paths.reject { |p| unobserved?(p) }
    end

    # Path-boundary matching, never a bare prefix: "secrets/x.stl" is not inside "secret". "." means
    # the root itself could not be listed, so nothing can be called absent.
    def unobserved?(path)
      @unreadable_dirs.any? { |d| d == "." || path == d || path.start_with?("#{d}/") }
    end

    # Step 1. Returns the observations that no live node claims — the input to step 2.
    def match_live_paths(files)
      # Reads #live's plucked rows, not AR objects: a no-op scan runs every 15 minutes forever and writes
      # nothing, so it loads zero models. A node is loaded by id only in the branches that write.
      # `content_hash` is plucked because the identity skip cannot compare what it did not read, and
      # (mtime, size) alone is too coarse for S3 (#unchanged?).
      files.reject do |o|
        row = live[o.rel_path]
        next false if row.nil?

        # `kind` is the raw DB value (pluck bypasses the model). If it ever became an AR enum, pluck
        # would return integers, this branch would fire for every node, and the next scan would tombstone
        # the whole library.
        if row.kind != "file"
          # A directory (or symlink) became a file. Reusing the row would change a node's kind under
          # everything pointing at it, so break cleanly.
          tombstone!(o.rel_path)
          next false # ...and the observation still needs a node: hand it to step 2.
        end

        if unchanged?(o, row.mtime, row.size, row.content_hash)
          # Skip without hashing and without loading the row: this is the whole cost of a no-op scan.
          next true
        end

        hash = hash_for(o)
        # A file we cannot read is not a file that is gone: leave the node as it was. Its path is
        # observed, so nothing below can tombstone it.
        if hash
          node = write!(@user.nodes.find(row.id), size: o.size, mtime: o.mtime, content_hash: hash)
          # Not optional: the bytes under a known path changed (a re-save in place, the most ordinary
          # event on a share). Previews resolve by [node_id, content_token], so without this the file shows
          # no preview for its current content (§14b).
          enqueue_thumbnail(node, hash)
        end
        true
      end
    end

    # Re-read after step 1, so a node step 1 tombstoned (kind collision) cannot be handled twice.
    def vanished_nodes(paths)
      return [] if paths.empty?
      # Ordered so ambiguous pairings resolve identically on every run.
      @user.nodes.present.where(kind: "file", storage_path: paths).order(:storage_path).to_a
    end

    # Step 2, decide (Reconciler::MovePlan). Returns [moves, doomed, leftovers]: the pairings, the
    # vanished nodes nothing explained, and the [observation, hash] pairs nothing claimed.
    def plan_moves(vanished, unmatched) = MovePlan.new(@identity).call(vanished, unmatched)

    # Reconciler::Identity: the incremental skip, and the content_hash it falls back to reading.
    def unchanged?(o, mtime, size, content_hash) = @identity.unchanged?(o, mtime, size, content_hash)
    def hash_for(o) = @identity.hash_for(o)

    # Step 2, apply. A move changes the row's key, and #write! re-keys it in #live; a stale entry would
    # leave the old path claimed by a node no longer there.
    def apply_moves!(moves)
      moves.each do |node, o, hash|
        write!(node, storage_path: o.rel_path, name: File.basename(o.rel_path),
                     parent_node_id: parent_id_for(o.rel_path),
                     mtime: o.mtime, size: o.size, content_hash: hash)
      end
    end

    # Eagerly render a thumbnail for content the scan just catalogued, new (`leftovers`) or changed in
    # place (`match_live_paths`).
    #
    # Best-effort: a render enqueue must never fail the scan. `hash` is the content_token for the
    # share/s3 port, the same value `stat` returns, which is what makes the preview findable.
    def enqueue_thumbnail(node, hash)
      Previews::Enqueue.call(user: @user, node_id: node.node_id,
                                    name: node.name, version_id: hash)
    rescue StandardError
      nil
    end

    # Steps 3 and 4. A file reappearing where a tombstoned one was revives that node. Without this the
    # partial unique index (live rows only) lets the create succeed with a new node_id, silently
    # orphaning every attachment the old node carried.
    #
    # Trade-off: different content placed at that path inherits the attachments, the same trade an
    # edit-in-place makes.
    #
    # Only scan tombstones keep a storage_path, so a trashed node (NULL path) is never revived here
    # (§14a, the two tombstone kinds).
    def create_or_revive!(o, hash)
      tomb = @user.nodes.where(storage_path: o.rel_path, deleted: true, kind: "file")
                  .order(id: :desc).first
      write!(tomb || @user.nodes.new(node_id: SecureRandom.uuid),
             name: File.basename(o.rel_path), kind: "file", deleted: false,
             storage_path: o.rel_path, parent_node_id: parent_id_for(o.rel_path),
             size: o.size, mtime: o.mtime, content_hash: hash)
    end

    # Directory nodes are synthesized from paths so parent_node_id forms the tree.
    #
    # Shallowest-first is structural: a directory is in #live before any child asks #parent_id_for
    # for it, so children resolve parents from the index without a query.
    def ensure_dirs(dirs)
      dirs.sort_by { |o| o.rel_path.count("/") }.each do |o|
        row = live[o.rel_path]
        if row && row.kind != "dir"
          # A file became a directory: break cleanly, as in the inverse case.
          tombstone!(o.rel_path)
          row = nil
        end

        # Computed before the skip because the skip compares it: a directory whose parent moved is
        # unchanged in every other column.
        parent_node_id = parent_id_for(o.rel_path)

        # Nothing to record on a skip: `row` is already #live's entry, which children read.
        next if row && unchanged_dir?(row, o, parent_node_id)

        node = row && @user.nodes.find(row.id)
        # Revive a tombstoned directory, for the same reason as a file. Not `find_or_initialize_by`, which
        # would ignore `deleted`. A live query, because #live holds present rows only.
        #
        # `deleted: true` states what reaching this line already means (no present row holds this path),
        # and lets the planner use `index_nodes_on_user_id_and_storage_path_tombstones` instead of reading
        # every node the user owns (reconciler_test pins the plan). Accepted cost: a web mkdir landing at
        # this path after #live was read fails this pass with RecordNotUnique, and the next pass finds
        # the row in #live. Dropping `deleted: true` to "fix" that brings back the read of every node.
        node ||= @user.nodes.where(storage_path: o.rel_path, kind: "dir", deleted: true)
                            .order(id: :desc).first
        # #write!, never a bare `update!`: the write-back into #live is what makes the memoized index safe.
        # Without it, a path that just became a directory still reads as the old file row, a file
        # observation there falls through to #create_or_revive!, and the insert hits the kind-agnostic
        # unique index on live storage_path: a RecordNotUnique that kills this scan and every scan after.
        write!(node || @user.nodes.new(node_id: SecureRandom.uuid),
               name: File.basename(o.rel_path), kind: "dir", deleted: false,
               storage_path: o.rel_path, parent_node_id:, mtime: o.mtime)
      end
    end

    # The dir twin of #unchanged?, deliberately not its copy. #unchanged? compares (mtime, size), and
    # every S3 directory observation has `mtime: nil, size: nil`, so a copy would be true for every
    # directory on every S3 pass: tombstoned dirs never revived, moved parents never repaired. The
    # tests pin the S3 leg for that reason.
    #
    # It compares the columns ensure_dirs writes (storage_path is the key and deleted is always false
    # for #live rows). `kind` is compared even though the caller handled the collision, so the
    # predicate stays true if the caller changes.
    def unchanged_dir?(row, o, parent_node_id)
      row.kind == "dir" && row.name == File.basename(o.rel_path) &&
        row.parent_node_id == parent_node_id && row.mtime == o.mtime
    end

    # A vanished directory is tombstoned too; otherwise a deleted `cad/` stays as an empty ghost folder.
    #
    # `unobserved?` applies as it does to files: everything beneath an unreadable directory is missing
    # only because we could not look.
    #
    # Reads #live, so the common pass loads no rows. Ordered by [-depth, path]: deepest-first so a child
    # goes before its parent, and the path as a tie-break because `sort_by` is not stable.
    def tombstone_vanished_dirs(dirs)
      observed = dirs.map(&:rel_path).to_set
      live.filter_map { |path, row|
        path if row.kind == "dir" && !observed.include?(path) && !unobserved?(path)
      }.sort_by { |path| [ -path.count("/"), path ] }
        .each { |path| tombstone!(path) }
    end

    # Answered from #live, which #ensure_dirs fills before any file asks. Re-querying would resolve
    # a parent against a newer snapshot than the one the rest of the pass decided from.
    def parent_id_for(rel)
      dir = File.dirname(rel)
      return nil if dir == "."
      live[dir]&.node_id
    end

    # One read of the live tree per pass: `storage_path => LiveRow`, over `present` rows only. Every
    # decision in a pass reads this one snapshot, never a second query of the same table.
    #
    # The invariant: this mirrors `present`, because #write! and #tombstone! are the only ways a pass
    # writes `nodes`, and each keeps this index in step. A write that goes around them leaves a stale
    # key; at #ensure_dirs that is a RecordNotUnique that kills every scan from then on.
    # reconciler_test compares this index with a fresh read of `present` after passes that reach every
    # write site.
    #
    # Plucked before the first write: #call's first statement reads it. Lazily memoized so an unused
    # Reconciler costs no query.
    #
    # `present` rows only, which is load-bearing: tombstone lookups by path stay live queries, served
    # by `index_nodes_on_user_id_and_storage_path_tombstones`. An index holding both could not tell
    # §14a's two tombstone kinds apart by path.
    def live
      @live ||= @user.nodes.present.where.not(storage_path: nil)
                    .pluck(:storage_path, :id, :node_id, :kind, :name, :mtime, :size,
                           :content_hash, :parent_node_id)
                    .to_h { |path, id, node_id, kind, name, mtime, size, hash, parent|
                      [ path, LiveRow.new(id:, node_id:, kind:, name:, mtime:, size:,
                                          content_hash: hash, parent_node_id: parent) ]
                    }
    end

    # The only two ways a pass writes `nodes` (see #live). Each writes the row, then puts #live in step.
    #
    # #write! is every write that leaves a node present: create, revive, move, re-stamp. A move evicts
    # the path the node left before recording the one it holds. Returns the node.
    def write!(node, **attrs)
      was = node.storage_path
      node.update!(**attrs)
      live.delete(was) if was && was != node.storage_path
      live[node.storage_path] = LiveRow.from(node)
      node
    end

    # #tombstone! is every write that takes a node out of `present`. A caller holding the node passes
    # it, to save the SELECT. `fetch`, not `[]`: a path #live does not hold is a caller bug.
    def tombstone!(path, node = nil)
      (node || @user.nodes.find(live.fetch(path).id)).update!(deleted: true)
      live.delete(path)
    end

    # The `kind: "file"` filter is load-bearing: this feeds #observable_live_paths, the guard's
    # denominator. Letting directory rows through inflates it and quietly raises how many files a pass
    # may tombstone, so the guard fails open.
    def live_file_paths
      live.select { |_path, row| row.kind == "file" }.keys.sort
    end
  end
end
