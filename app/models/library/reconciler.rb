module Library
  # Turns "what's on disk now" into creates / updates / moves / tombstones on `nodes`.
  #
  # The matching ORDER is the product promise, and each step exists because the one before it
  # cannot answer the case:
  #
  #   1. live path match  — the same path is the same file (cheap, and the overwhelming case)
  #   2. move-pair by (content_hash, size) — recovers a rename or a move
  #   3. revive a tombstone at the path — a file restored where a deleted one used to be
  #   4. create           — genuinely new
  #
  # A rename that loses its node_id breaks every project attachment, BOM link, tag, and preview
  # pointing at that file. Users reorganize a NAS constantly, so this is not an edge case.
  #
  # Step 2 MUST come before step 3: a `b.stl -> a.stl` move where a.stl was itself deleted would
  # otherwise fight the tombstone at a.stl, and the move — the case with a live node_id to keep
  # — is the one that must win. #call runs the four steps in that order, visibly.
  #
  # The Scanner OBSERVES; this DECIDES. The split is what lets the matching algorithm be tested
  # without a filesystem (inject `reader:`) and the walk be tested without a database.
  #
  # WHERE THE IDENTITY COMES FROM, and why this is asymmetric. Steps 1 and 2 both turn on
  # content_hash, and this class was built to compute it LAZILY — `reader:`/`root:`, on demand,
  # only for a file the (mtime, size) skip says actually changed. That is right when identity
  # costs a read of the bytes, which on a mounted share it does: it is what keeps a 2TB archive
  # from being re-read every pass.
  #
  # It is exactly wrong for an observer that gets identity FREE. S3 hands the ETag over in the
  # listing, so lazily "saving" a read would mean downloading the object to recompute a value we
  # were already given — a full egress of the bucket to index a library the user already has.
  # So an Observation MAY carry its own content_hash (Library::Observation), and when it does
  # this class takes it verbatim: hash_for never calls the reader, and the skip compares the
  # identity rather than inferring change from a coarser (mtime, size). An observer that cannot
  # know it leaves the field nil and gets the lazy path, unchanged.
  #
  # The rule underneath both: an observer is never made to pay twice for something it already
  # knows, and never made to claim something it does not.
  #
  # WHY THIS WRITES `nodes` DIRECTLY, bypassing Sync::Mutation — whose header states that every
  # change to the tree funnels through it: no `next_seq!`, no changelog entry, `updated_seq`
  # stays 0. Share libraries are `syncable: false` (FileLayer::Share#capabilities), so there are
  # no devices and no changelog consumers. This is the one place a tree write legitimately
  # bypasses Mutation — routing a scan through it would mint a changelog entry per file for
  # readers that do not exist, and the changelog is an explicit tripwire for this phase
  # (spec §10). A reader who knows Mutation should read this paragraph, not a bug.
  #
  # WHY NO TRANSACTION, when every neighbor (Sync::Mutation, SubtreeDelete, Gc.prune_version!)
  # wraps its work in one: a pass hashes what may be a 2TB tree, so a transaction spanning it
  # would pin a connection and a snapshot open for hours to buy atomicity nobody needs. A scan
  # is a periodic observation, not a user's edit — and it is idempotent, so a crash mid-pass is
  # repaired by the next pass rather than by a rollback (tombstone-then-crash revives on the
  # next pass; a ghost directory survives one extra pass). Per-row `update!` is already atomic,
  # which is the only atomicity a single node's correctness needs.
  #
  # THREE PARTS ARE NESTED OBJECTS, each with one question: Identity (a file's content_hash, and
  # the skip), MovePlan (step 2's decision) and MassDeletionGuard (may this pass tombstone that
  # many?). Everything that WRITES stays here, because every write keeps #live in step.
  class Reconciler
    # How much of the observable library one pass may tombstone before we assume the input is a
    # lie rather than the user's intent.
    DEFAULT_MAX_DELETE_PCT = 20

    # One row of #live. Named fields rather than the bare Array this used to destructure, because
    # the row grew from five values to eight and a mis-ordered destructure of eight is silent.
    #
    # IMMUTABLE, and that is what makes #live's invariant a property of the code rather than a
    # promise in a comment: a row is REPLACED, by #write! or #tombstone!, never re-stamped where it
    # sits, so there is no third way for a pass to change what #live says. It was a mutable
    # keyword_init Struct while the write sites re-stamped fields by hand, and that form also let a
    # constructor that forgot a key default it to nil silently; a Data refuses a missing one.
    # `.from` is the one constructor a write uses; the pluck in #live builds its rows directly. It
    # costs one object per live node over the Array the pluck block allocated anyway.
    LiveRow = Data.define(:id, :node_id, :kind, :name, :mtime, :size, :content_hash,
                          :parent_node_id) do
      def self.from(node)
        new(id: node.id, node_id: node.node_id, kind: node.kind, name: node.name, mtime: node.mtime,
            size: node.size, content_hash: node.content_hash, parent_node_id: node.parent_node_id)
      end
    end

    # `root` is where a rel_path resolves to real bytes; `reader` replaces reading them at all
    # (tests inject it, so the algorithm needs no filesystem). One of the two is required.
    #
    # The root is passed IN rather than taken from `FileLayer.current.root`: the Reconciler is
    # given its observations, so reaching for the global to resolve them would couple it to a
    # deployment-wide setting that is `Chunk` (which has no root at all) in most runs — a
    # NoMethodError in exactly the tests that matter. The Scanner already knows its root.
    #
    # `unreadable_dirs` is part of the observation, not a separate concern: it is the Scanner
    # saying "and here is what I could not see." A pass that tombstones on absence is only
    # entitled to do so where it actually looked, so the two must arrive together — which is why
    # it is REQUIRED rather than defaulted to []. A caller who forgets it would get, silently,
    # the exact data loss this argument exists to prevent: every file under an unreadable
    # directory tombstoned because we could not look. `unreadable_dirs: []` at a call site is a
    # claim ("the walk was complete"), and it should have to be made out loud.
    # (A `Scanner::Report = Data.define(:observations, :unreadable_dirs)` would make "arrive
    # together" a type rather than a promise. Not worth the restructure at this signature size.)
    #
    # `max_delete_pct` overrides the mass-deletion threshold. It exists so a test can say "this
    # fixture is not about the guard" in one visible keyword (100 = never refuse) instead of
    # every two-file fixture tripping a percentage written for a NAS. Nil means the deployment's
    # setting, which is the only thing production ever passes.
    def initialize(user, observations:, unreadable_dirs:, max_delete_pct: nil,
                   root: nil, reader: nil)
      raise ArgumentError, "a root: or a reader: is required" if root.nil? && reader.nil?
      @user = user
      @observations = observations
      @unreadable_dirs = unreadable_dirs
      @guard = MassDeletionGuard.new(unreadable_dirs:, max_delete_pct:)
      @identity = Identity.new(root: root && Pathname.new(root).expand_path, reader:)
    end

    # The live file nodes these observations do not account for — the set this pass would
    # tombstone, before move-pairing rescues the renames among them.
    #
    # PURE and WRITE-FREE, and public, because the mass-deletion guard has to ask "how many files
    # would this scan tombstone?" BEFORE any of them are tombstoned. Sharing this one definition
    # is the point: if the guard recomputed the missing-set on its own, any later change to what
    # counts as accounted-for (symlinks, a new skip case) would silently leave the guard guarding
    # a different number than the one #call actually acts on — a quiet failure in the code whose
    # entire job is being loud.
    #
    # It remains an UPPER BOUND on the tombstones: a renamed file's old path is genuinely missing
    # from disk and appears here, and only move-pairing later rescues it. The guard must NOT read
    # this number directly — see #guard_mass_deletion!.
    def vanished_paths
      observed = @observations.reject(&:dir).map(&:rel_path).to_set
      observable_live_paths.reject { |p| observed.include?(p) }
    end

    def call
      dirs, files = @observations.partition(&:dir)

      # Both read the memoized observable set, so the guard's numerator and its denominator are
      # drawn from one pluck — and both are computed BEFORE any write.
      #
      # `vanished` is the UPPER BOUND, not the tombstone set: it still contains every renamed
      # file's old path. Only `doomed` below — what pairing could not explain — is what would
      # actually be tombstoned, and it is the only one the guard may read. Conflating the two is
      # precisely the bug this design exists to avoid, so the names are kept apart.
      vanished         = vanished_paths
      observable_count = observable_live_paths.size

      ensure_dirs(dirs)
      unmatched = match_live_paths(files)                                      # 1
      moves, doomed, leftovers = plan_moves(vanished_nodes(vanished), unmatched) # 2 (decide)

      # The guard sits HERE — after pairing has settled which of the vanished are merely moved,
      # and before the first destructive write. Earlier is not possible (pairing is what turns
      # the upper bound into the real tombstone set) and later is not safe.
      #
      # Steps 1 and ensure_dirs have already written by now, which is deliberate and not a
      # partial-apply hazard: both only write nodes for paths this pass actually OBSERVED —
      # including, on a kind collision, tombstoning the node whose kind changed. That tombstone
      # rests on positive evidence (a path observed with a different kind), not on absence, so it
      # is correct whether or not the guard fires, and it is revivable. And in the case the guard
      # exists for — an unmounted NAS, zero observations — both are handed empty lists and write
      # nothing at all before the raise.
      guard_mass_deletion!(doomed.size, observable_count)

      apply_moves!(moves)                                      # 2 (apply)
      # Each doomed node is already loaded, and is handed over so tombstoning it costs no SELECT.
      doomed.each { |node| tombstone!(node.storage_path, node) }
      leftovers.each do |o, hash|                                # 3 & 4
        enqueue_thumbnail(create_or_revive!(o, hash), hash)
      end
      tombstone_vanished_dirs(dirs)
      # nil on purpose. Task 9's ScanJob reads #unreadable_dirs off the Scanner instance and
      # wants nothing from this return value, so there is still no caller to design a result for.
      nil
    end

    private

    # Reconciler::MassDeletionGuard: refuse a pass that would tombstone an implausible share of the
    # library. `doomed_count` is the POST-pairing count; the guard's own comment says why.
    def guard_mass_deletion!(doomed_count, observable_count) =
      @guard.check!(doomed_count, observable_count)

    # Live file paths this pass was actually in a position to see. An unreadable directory's
    # subtree is absent from the observations through no fault of the filesystem's CONTENTS —
    # Dir.children raised, so we never looked. Excluding it here rather than in the guard is the
    # whole point: #call reads the same method, so it cannot tombstone what the guard never
    # counted. Two definitions and the guard approves a pass that then deletes files it did not
    # know about.
    #
    # MEMOIZED so the guard's numerator and denominator are literally one snapshot rather than
    # two independent plucks that merely happen to agree (there is no transaction — see the class
    # header — so 2b's write path could otherwise slip between them). A Reconciler is already
    # single-use: #live accumulates this pass's writes across #call, so caching the pre-write tree
    # here is consistent with what the object already is. It also halves the pluck of the whole
    # live-file path set.
    def observable_live_paths
      @observable_live_paths ||=
        @unreadable_dirs.empty? ? live_file_paths : live_file_paths.reject { |p| unobserved?(p) }
    end

    # Path-boundary matching, never a bare string prefix: "secrets/x.stl" is not inside "secret".
    # "." is the Scanner's report that the ROOT itself could not be listed — nothing was observed,
    # so nothing can be called absent.
    def unobserved?(path)
      @unreadable_dirs.any? { |d| d == "." || path == d || path.start_with?("#{d}/") }
    end

    # Step 1. Returns the observations that no live node claims — the input to step 2.
    def match_live_paths(files)
      # PLUCKED, not loaded: the decisions below read exactly four columns (kind, mtime, size,
      # content_hash) and in the common case write NOTHING, so instantiating an AR object per live
      # node buys nothing and costs the whole tree's worth of memory. The pluck itself now lives
      # in #live — this method used to take its OWN, which is the duplication that finding closed;
      # everything the paragraphs below argue about its shape and cost is unchanged, and #live
      # carries the three columns the dir half additionally needs.
      #
      # THE COMMON CASE IS A NO-OP SCAN — every 15 minutes, forever, with nothing changed. The
      # previous `index_by(&:storage_path)` loaded a full AR object per live node to discover
      # precisely that. Plucking the columns it actually reads, and materializing a node ONLY in
      # the two branches that write, leaves a no-op pass loading zero AR objects. Measured:
      #
      #   20k-file no-op scan   0.159s / 552k objects (27.6/file)  ->  0.061s / 311k (15.6/file)
      #   50k-node no-op scan   +67.1 MB RSS                        ->  +22.7 MB RSS
      #
      # The allocations that remain are the pluck's own rows and the Observations, not the tree.
      #
      # The `id` is plucked solely so a branch that DOES write can load its row. That costs one
      # SELECT per written node — a real regression against the single query this used to do —
      # and it is the right trade: a node only reaches those branches if its bytes are being
      # hashed (a file read that dwarfs a primary-key lookup) or its kind changed (rare), while
      # the pass that pays nothing is the one that runs every quarter hour.
      # `content_hash` is plucked for the identity skip below — a sixth value out of the query
      # that was already reading the row, not a sixth query. It is NOT free, and the number is
      # here so the next person does not have to re-derive it: one more string materialized per
      # live node. A/B'd on one machine, 20k-file no-op scan, 5 columns -> 6:
      #
      #   0.024s / 160k objects (8.0/file)  ->  0.028s / 180k objects (9.0/file)
      #
      # +1 object/file exactly, ~17% on a pass that is pluck-bound by construction. Paid because
      # the skip cannot compare an identity it did not read, and (mtime, size) alone is provably
      # too coarse for S3 (see #unchanged?). It does not scale with library SIZE any differently
      # than the five columns already did.
      files.reject do |o|
        row = live[o.rel_path]
        next false if row.nil?

        # NOTE: `kind` is the RAW DB value here (pluck bypasses the model), not `node.file?`.
        # Identical today — kind is a plain string column. But if it ever became an AR enum,
        # pluck would hand back the integer and this branch would fire for EVERY node,
        # tombstoning the whole library on the next scan. Remote; cheap to say; and this file
        # has punished exactly this shape of assumption before.
        if row.kind != "file"
          # The path used to be a directory (or a symlink) and is now a file. Reusing the row
          # would silently change a node's kind under everything that points at it; a clean
          # break is the honest answer.
          tombstone!(o.rel_path)
          next false # ...and the observation still needs a node: hand it to step 2.
        end

        if unchanged?(o, row.mtime, row.size, row.content_hash)
          # Skip WITHOUT hashing, and — note the early return — without ever loading the row. In
          # a no-op scan every file lands here, which is what makes that pass cost a single
          # pluck, and the no-op scan is the one that runs every 15 minutes forever.
          next true
        end

        hash = hash_for(o)
        # A file we cannot read is NOT a file that is gone: leave the node exactly as it was.
        # It is claimed either way (its path is observed, so vanished_paths never listed it),
        # so nothing below can tombstone it. The next pass picks it up when the blip clears.
        # The row is loaded only once `hash` proves there is something to write.
        if hash
          node = write!(@user.nodes.find(row.id), size: o.size, mtime: o.mtime, content_hash: hash)
          # THIS IS THE SAVE PATH, and the enqueue is not optional here. Reaching this line means
          # the bytes under a path the catalog already knew have CHANGED — a file re-saved in
          # place, which for a share library is the single most ordinary thing that happens to
          # it. Previews are keyed by [node_id, content_token]; without this the row rendered
          # from the previous content is stranded and the file has no preview for what is
          # actually on disk. It is the same eager render `leftovers` does, on the other half of
          # the same question, and it was missing for both share and s3 (one Reconciler).
          enqueue_thumbnail(node, hash)
        end
        true
      end
    end

    # The nodes behind vanished_paths. Re-read after step 1 so anything step 1 tombstoned (a
    # kind collision) is already gone from `present` and cannot be handled twice.
    def vanished_nodes(paths)
      return [] if paths.empty?
      # Ordered so ambiguous pairings resolve identically on every run.
      @user.nodes.present.where(kind: "file", storage_path: paths).order(:storage_path).to_a
    end

    # Step 2, DECIDE -- Reconciler::MovePlan. Returns [moves, doomed, leftovers]: the pairings, the
    # vanished nodes nothing explained, and the [observation, hash] pairs nothing claimed.
    def plan_moves(vanished, unmatched) = MovePlan.new(@identity).call(vanished, unmatched)

    # Reconciler::Identity: the incremental skip, and the content_hash it falls back to reading.
    def unchanged?(o, mtime, size, content_hash) = @identity.unchanged?(o, mtime, size, content_hash)
    def hash_for(o) = @identity.hash_for(o)

    # Step 2, APPLY. A move is the one write that changes a row's KEY rather than its columns, and
    # #write! re-keys it in #live — a stale entry would leave the old path claimed by a node that
    # no longer sits there.
    def apply_moves!(moves)
      moves.each do |node, o, hash|
        write!(node, storage_path: o.rel_path, name: File.basename(o.rel_path),
                     parent_node_id: parent_id_for(o.rel_path),
                     mtime: o.mtime, size: o.size, content_hash: hash)
      end
    end

    # Eagerly render a thumbnail for content the scan just put in the catalog — whether the file
    # is NEW to it (`leftovers`) or was already there and its bytes CHANGED (`match_live_paths`).
    # Both callers matter and neither is the general case: the first is an import, the second is
    # a save, and a library that is a mounted NAS gets far more of the second.
    #
    # Best-effort by construction: a render enqueue must NEVER fail the scan, which is
    # tombstoning and reviving the whole library. `Enqueue` self-guards on renderer presence
    # (nil for a non-renderable name), and `hash` is the content_token for the share/s3 port --
    # the same value `stat` returns, which is what makes the row findable by the UI.
    def enqueue_thumbnail(node, hash)
      Previews::Enqueue.call(user: @user, node_id: node.node_id,
                                    name: node.name, version_id: hash)
    rescue StandardError
      nil
    end

    # Steps 3 & 4. A file reappearing where a tombstoned one used to be REVIVES that node rather
    # than creating a new one alongside it. Without this, the partial unique index on
    # (user_id, storage_path) WHERE deleted = false lets the create succeed with a NEW node_id,
    # silently orphaning every attachment the old node carried. (Before that index it raised
    # RecordNotUnique and killed the scan — loud. The index made the data loss quiet.)
    #
    # Trade-off: if the user deliberately put DIFFERENT content at that path, the attachment now
    # points at it. That is the same trade already accepted for an edit-in-place, which likewise
    # keeps its node_id when the bytes change.
    #
    # Returns the node — revived or new — because the caller enqueues an eager thumbnail for it.
    def create_or_revive!(o, hash)
      tomb = @user.nodes.where(storage_path: o.rel_path, deleted: true, kind: "file")
                  .order(id: :desc).first
      write!(tomb || @user.nodes.new(node_id: SecureRandom.uuid),
             name: File.basename(o.rel_path), kind: "file", deleted: false,
             storage_path: o.rel_path, parent_node_id: parent_id_for(o.rel_path),
             size: o.size, mtime: o.mtime, content_hash: hash)
    end

    # Directory nodes are synthesized from paths so parent_node_id still forms the tree — that
    # is what keeps browse/search/tags working unmodified across backends.
    #
    # Shallowest-first is STRUCTURAL, not defensive: a directory's row is in #live before any of
    # its children asks #parent_id_for for it — #write! records it, or it was there all along and
    # the skip below leaves it — so children read the parent straight out of that index, which is
    # also what kills the per-file parent lookup. (The Scanner already emits parent-before-child,
    # which reconciler_test pins; this sort means the Reconciler does not depend on it.)
    def ensure_dirs(dirs)
      dirs.sort_by { |o| o.rel_path.count("/") }.each do |o|
        row = live[o.rel_path]
        if row && row.kind != "dir"
          # The path used to be a file and is now a directory. Same reasoning as the inverse
          # case above: break cleanly rather than mutate a node's kind under its references.
          tombstone!(o.rel_path)
          row = nil
        end

        # Computed BEFORE the skip because the skip compares it — a directory whose parent moved
        # is unchanged in every other column, and that is the case the naive skip drops.
        parent_node_id = parent_id_for(o.rel_path)

        # Nothing to record on the skip: `row` IS #live's entry for this path, and that entry is
        # what this directory's children read their parent from.
        next if row && unchanged_dir?(row, o, parent_node_id)

        node = row && @user.nodes.find(row.id)
        # Reviving a tombstoned directory is right for the same reason it is right for a file,
        # and is why this cannot simply be `present.find_or_initialize_by`: that would ignore
        # `deleted` and pick an arbitrary row when both a tombstone and a live node exist. It
        # stays a LIVE query — #live holds `present` rows only and a tombstone is exactly what it
        # cannot answer for.
        #
        # `deleted: true` SAYS WHAT REACHING THIS LINE ALREADY MEANS — no present row holds this path
        # (`row` was nil, or was the file tombstoned just above) — and it is what lets the planner
        # use `index_nodes_on_user_id_and_storage_path_tombstones`. Without it this read every node
        # the user owns, once per directory a pass writes (reconciler_test pins the plan). The one
        # input it changes: a web mkdir landing at this exact path AFTER #live was plucked used to be
        # adopted here; now the insert below meets the live-row unique index and fails this pass,
        # and the next pass finds that row in #live.
        node ||= @user.nodes.where(storage_path: o.rel_path, kind: "dir", deleted: true)
                            .order(id: :desc).first
        # THE WRITE-BACK INTO #live IS WHAT MAKES THE MEMOIZED INDEX SAFE, which is why this is a
        # #write! and never a bare `update!`. #live is plucked before any write; #match_live_paths
        # reads the SAME index afterwards. Without the write-back, a path that has just become a
        # directory still reads as the old FILE row there, a file observation for it falls through
        # to #create_or_revive!, and that create hits `index_nodes_on_user_id_and_storage_path`
        # (unique, WHERE deleted = false, KIND-AGNOSTIC, and unvalidated in the model) — a raw
        # ActiveRecord::RecordNotUnique that kills this scan and every scan after it. The old code
        # survived that case only by accident, because `match_live_paths` re-plucked AFTER this
        # method ran.
        write!(node || @user.nodes.new(node_id: SecureRandom.uuid),
               name: File.basename(o.rel_path), kind: "dir", deleted: false,
               storage_path: o.rel_path, parent_node_id:, mtime: o.mtime)
      end
    end

    # "The row already equals what #ensure_dirs would write" — the dir twin of #unchanged?, and
    # DELIBERATELY NOT ITS COPY.
    #
    # #unchanged? compares (mtime, size), which is right for a file and catastrophic here: EVERY
    # S3 directory observation carries `mtime: nil, size: nil` (s3_observer.rb#dir_observations
    # explains why — S3 has no directory mtime, and every available invention is worse than nil).
    # So a literal twin evaluates `nil == nil && nil == nil` and is TRUE for every directory on
    # every S3 pass, forever: a tombstoned dir is never revived, a re-pointed parent_node_id is
    # never repaired, a drifted name is never fixed. On share, dir mtime is a real stat value, so
    # the bug would be S3-ONLY — this repo's recorded failure shape (§14b), and the reason the
    # tests for this pin the S3 leg specifically.
    #
    # So it compares the COLUMNS ensure_dirs writes. Two of the six are equal by construction and
    # are therefore not compared: `storage_path` is this index's key, and `deleted` is false for
    # every row #live holds. `kind` IS compared even though the caller has already handled the
    # collision — it is one of the written columns, and a skip predicate that trusts its caller's
    # control flow is a skip predicate that stops being true when the caller is edited.
    def unchanged_dir?(row, o, parent_node_id)
      row.kind == "dir" && row.name == File.basename(o.rel_path) &&
        row.parent_node_id == parent_node_id && row.mtime == o.mtime
    end

    # A directory that is gone is gone: without this, deleting `cad/` tombstones its files but
    # leaves `cad` itself live forever — an empty ghost folder in every browse view, and a
    # parent_node_id that resolves to a directory the user deleted.
    #
    # Deepest-first, so a child is tombstoned before its parent.
    #
    # `unobserved?` applies here exactly as it does to files: an unreadable directory is itself
    # observed (its parent listed it) but everything BENEATH it is not, so `secret/sub` is
    # missing from the observations only because Dir.children(secret) raised. Tombstoning it
    # would delete a directory we were never able to look inside.
    # Reads #live rather than loading every live directory as a full AR object — the common pass
    # tombstones NONE of them, so the old version's whole cost was instantiating the tree to
    # discover that. Rows are loaded only for the ones actually being written, which in a steady
    # state is zero.
    #
    # Ordered by [-depth, path]: deepest-first is the requirement above, and the path is the
    # tie-break the old `.order(:storage_path)` supplied — `sort_by` is not stable, so leaving
    # depth alone as the key would make same-depth order arbitrary between runs.
    def tombstone_vanished_dirs(dirs)
      observed = dirs.map(&:rel_path).to_set
      live.filter_map { |path, row|
        path if row.kind == "dir" && !observed.include?(path) && !unobserved?(path)
      }.sort_by { |path| [ -path.count("/"), path ] }
        .each { |path| tombstone!(path) }
    end

    # A hash hit in #live for any directory this scan observed — #ensure_dirs has put each one
    # there before any file can ask — and the same index answers for a parent that is NOT among
    # the observations (a partial scan, or a caller passing files without their dirs).
    # Re-querying instead would reintroduce what #live exists to end — two readings of the tree
    # taken at two points in one pass: a parent resolved against a snapshot newer than the one the
    # rest of the pass decided from.
    def parent_id_for(rel)
      dir = File.dirname(rel)
      return nil if dir == "."
      live[dir]&.node_id
    end

    # ONE READ OF THE LIVE TREE PER PASS — `storage_path => LiveRow`, over `present` rows only.
    #
    # There used to be FOUR readings of the same table per pass, taken at four different points
    # relative to this pass's own writes: `match_live_paths`' pluck, `live_file_paths`' pluck,
    # `ensure_dirs`' find_by PER OBSERVED DIRECTORY, and `tombstone_vanished_dirs` loading every
    # live dir as a full AR object to discover that none should be tombstoned. Both observers emit
    # an observation for every directory on every pass (scanner.rb, s3_observer.rb#dir_observations),
    # so the per-directory SELECT was not amortized by anything. Measured on a no-op scan before
    # this change, and the shape is the finding: SELECT = dirs + 3, INDEPENDENT OF FILE COUNT —
    # 20 dirs/80 files = 23, 20 dirs/400 files = 23, 50 dirs/80 files = 53. It is now a flat 1 at
    # every one of those, and at 200 dirs.
    #
    # A/B on one machine, the SAME no-op pass over 500 dirs / 5000 files, old code vs new:
    #
    #   queries   503     ->  1
    #   objects   286,349 ->  79,832
    #   time      0.179s  ->  0.011s
    #
    # The nine columns are NOT free and the number is here so nobody has to re-derive it: this
    # pluck costs +2.0 objects/node over the six-column one it replaces (7.0/node -> 9.0/node,
    # A/B'd at 20k live nodes, and ~+11ms on the pluck itself). It is paid back many times over
    # because the SECOND full pluck of the same table is gone, along with an AR object per
    # directory in two places.
    #
    # The file half already made exactly this argument one level down (#match_live_paths, and
    # #observable_live_paths' "literally one snapshot rather than two independent plucks that
    # merely happen to agree"). The dir half never got it. This is that.
    #
    # THE INVARIANT: this mirrors `present`, and it holds because #write! and #tombstone! are the
    # ONLY ways a pass writes `nodes` — each keeps this index in step with the row it just wrote.
    # It used to be kept by hand at every write site, and a site was missed: this comment once
    # counted four while claiming "every", #call's doomed loop was a fifth, and review found its
    # stale key (0a160454). A write that goes around the two helpers and leaves a key stale fails
    # reconciler_test, which compares this index with a fresh read of `present` after passes that
    # reach every write site. Mutation-checked site by site, with ONE recorded blind spot: a bypass
    # at either kind-collision tombstone is invisible. At #ensure_dirs the same key is rewritten in
    # the same iteration, before anything reads it; at #match_live_paths it is rewritten by
    # #create_or_revive! or #apply_moves!, or — for an unreadable new file, whose observation
    # #plan_moves drops — removed by #tombstone_vanished_dirs re-tombstoning the already-deleted
    # row, the same end state either way. The helper is what keeps those two right; the call
    # order only hides it when they are not. Not tidiness: see #ensure_dirs, where a directory
    # missing from here is a RecordNotUnique that kills every scan forever.
    #
    # PLUCKED BEFORE THE FIRST WRITE, and #call is what guarantees it — its first statement is
    # `vanished_paths`, which reads #live_file_paths, which forces this. Lazily memoized rather
    # than built in the constructor so a Reconciler that is never #call'd costs no query.
    #
    # `present` ROWS ONLY, which is load-bearing and not an optimization: #create_or_revive! and
    # #ensure_dirs both query for TOMBSTONES by path, and those stay live queries. §14a's two
    # tombstone kinds must not be collapsed, and an index that held both could not tell them
    # apart by path alone.
    # Keeping those lookups live costs one seek each, not a read of every node the user owns:
    # `index_nodes_on_user_id_and_storage_path_tombstones` (partial, `deleted = true`) is the
    # database's index over the tombstones this one leaves out.
    def live
      @live ||= @user.nodes.present.where.not(storage_path: nil)
                    .pluck(:storage_path, :id, :node_id, :kind, :name, :mtime, :size,
                           :content_hash, :parent_node_id)
                    .to_h { |path, id, node_id, kind, name, mtime, size, hash, parent|
                      [ path, LiveRow.new(id:, node_id:, kind:, name:, mtime:, size:,
                                          content_hash: hash, parent_node_id: parent) ]
                    }
    end

    # THE ONLY TWO WAYS A PASS WRITES `nodes` (see #live's invariant). Each writes the row first and
    # then puts #live in step with it.
    #
    # #write! is every write that leaves a node PRESENT — create, revive, move, re-stamp. A move is
    # the one that changes the row's KEY, so the path the node left is evicted before the path it
    # now holds is recorded. Returns the node.
    def write!(node, **attrs)
      was = node.storage_path
      node.update!(**attrs)
      live.delete(was) if was && was != node.storage_path
      live[node.storage_path] = LiveRow.from(node)
      node
    end

    # #tombstone! is every write that takes a node OUT of `present` — a kind collision, a doomed
    # file, a vanished directory. A caller already holding the node passes it, which is what keeps
    # the doomed loop at no SELECT; otherwise the row #live names at `path` is loaded. `fetch`, not
    # `[]`: a path #live does not hold is a bug in the caller, and it should say so here.
    def tombstone!(path, node = nil)
      (node || @user.nodes.find(live.fetch(path).id)).update!(deleted: true)
      live.delete(path)
    end

    # THE `kind: "file"` FILTER MOVED OUT OF SQL AND INTO RUBY HERE, and forgetting it is a
    # FAIL-OPEN bug in the mass-deletion guard rather than a wrong list. This feeds
    # #observable_live_paths, which is the guard's DENOMINATOR — so letting directory rows
    # through inflates it and quietly raises the number of files a pass may tombstone. Measured
    # on this backend's own stated shape, a directory-heavy archive (90 files, 120 dirs): 20
    # deletions read as 22.2% with the filter and REFUSE, and 9.5% without it and PERMIT.
    #
    # Sorted here rather than by SQL, and verified set-identical to the old
    # `.where(kind: "file").order(:storage_path).pluck` it replaces.
    def live_file_paths
      live.select { |_path, row| row.kind == "file" }.keys.sort
    end
  end
end
