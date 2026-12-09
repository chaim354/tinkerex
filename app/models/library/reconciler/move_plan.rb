module Library
  class Reconciler
    # STEP 2, DECIDE: which vanished nodes were merely MOVED, by (content_hash, size). Writes
    # nothing -- Reconciler#call applies the moves, and reads `doomed` for the mass-deletion guard
    # while every one of those nodes is still live.
    class MovePlan
      def initialize(identity)
        @identity = identity
      end

      # Step 2, DECIDE. Pair a vanished path with an unexplained new one by (content_hash, size) —
      # that is a move. Returns [moves, doomed, leftovers]: the pairings, the vanished nodes nothing
      # explained, and the [observation, hash] pairs nothing claimed (for steps 3-4).
      #
      # Deciding and applying are split so the guard can read the real tombstone count — `doomed` —
      # while every one of those nodes is still live. Fused, the only number available before the
      # first tombstone is the rename-inflated upper bound.
      def call(vanished, unmatched)
        # filter_map: an unreadable NEW file yields no hash, so it cannot be paired and must not
        # be created half-indexed (a node with a nil content_hash is a preview that can never be
        # keyed). Leaving it out entirely means the next pass indexes it properly.
        #
        # READ THIS BEFORE "FIXING" IT. Dropping an observation here does not skip a step for it —
        # `candidates` is what becomes `leftovers`, which is what create_or_revive! indexes, so a
        # dropped observation is NEVER INDEXED AT ALL. No error, no log, no node. The comment above
        # is what makes that acceptable, and it rests entirely on hash_for's nil being TRANSIENT:
        # its only nil comes from `rescue SystemCallError`, i.e. an EACCES/ENOENT blip on a share,
        # which clears and the next pass indexes the file. An observer whose identity could be
        # PERMANENTLY underivable would be invisible here forever instead — a file in the library
        # that simply never appears. That is why FileLayer::S3::ObjectIdentity is TOTAL (md5: /
        # sha256: / etag:, never nil): nothing from S3 can reach this branch, so the assumption
        # above stays true and this line stays as it is. Weakening either half re-arms it.
        candidates = unmatched.filter_map { |o| (h = hash_for(o)) && [ o, h ] }
        # Bucketed by the pairing key, so a vanished node probes only the byte-identical
        # candidates instead of scanning all of them. `group_by` preserves each bucket's original
        # order, and a missing key reads as nil rather than mutating the hash.
        by_key = candidates.group_by { |o, h| [ h, o.size ] }
        moves = []
        doomed = []
        claimed = {}.compare_by_identity

        vanished.each do |node|
          pair = best_pairing(by_key, node)
          if pair
            # Consumed as we go — from the bucket, so no later node can pair with it, and from
            # `claimed`, so it is excluded from the leftovers handed to steps 3 & 4. Both are
            # keyed by object identity: two candidates are `==` if their observation and hash
            # match, and `delete`/`reject` would then drop the wrong one.
            o, hash = pair
            by_key[[ hash, o.size ]].delete_if { |c| c.equal?(pair) }
            claimed[pair] = true
            moves << [ node, o, hash ]
          else
            # Tombstone, never destroy: a project shows "file missing" instead of an attachment
            # silently vanishing. A move AND an edit within one interval is indistinguishable
            # from delete+create — the bytes changed, so there is nothing left to pair on — and
            # degrades to exactly that. Accepted and tested, not silent.
            doomed << node
          end
        end

        # `candidates`, minus what pairing consumed, in its original order.
        [ moves, doomed, candidates.reject { |p| claimed.key?(p) } ]
      end

      private

      # Several byte-identical files make pairing non-unique (a CAD library is full of them), so
      # "the right answer" does not exist. Prefer the candidate sharing the longest directory
      # prefix with the old path, then lexical: any DETERMINISTIC answer beats a crash or a lost
      # file. Returns the [observation, hash] pair, or nil when nothing matches.
      #
      # Why bucketing gives the SAME answer the old full scan gave — and the argument matters,
      # because the obvious one is wrong. It is NOT "the tie-break key is unique so min_by cannot
      # tie": that leans on rel_path uniqueness, a property of the INPUT that nothing here
      # enforces, so a future second observation source would appear to invalidate this code when
      # it in fact would not.
      #
      # The real guarantee is order, and it holds even when the key ties: `group_by` preserves
      # array order, so a bucket IS exactly the subsequence the old `each_index.select` walked, in
      # the same order — and `min_by` returns the FIRST minimum. Same sequence, same rule, same
      # element.
      #
      # Do not weaken the key to just the prefix length. That is not a correctness argument (the
      # above still holds) but a legibility one: a key that ties often makes the answer depend on
      # an ordering nobody reading this would think to check.
      #
      # This used to scan every candidate per vanished node, under a comment claiming "O(n*m) by
      # design: 10k renamed files measures at ~2s of CPU, which is dwarfed by the hashing those
      # same 10k files already require." BOTH halves were wrong, which is why it survived:
      #
      #   - the number was off by ~4.5x. A full 10k all-renamed reconcile measured 8.88s, not ~2s,
      #     and the shape was plainly super-linear: 2k/5k/10k = 0.93s / 3.09s / 8.88s.
      #   - "dwarfed by the hashing" cannot hold, because hashing is LINEAR and this was QUADRATIC.
      #     A crossover is built into the claim: it stops being true exactly when the library grows
      #     big enough for it to matter. Extrapolated, 100k renames ran ~15 min — and ScanJob fires
      #     every 15 minutes, so a large reorganization was on course to overlap itself.
      #
      # Bucketing by the pairing key makes the common case (distinct bytes -> buckets of 1) a hash
      # lookup. Measured, all-files-renamed, distinct bytes:
      #
      #    2k   0.93s -> 0.64s     10k   8.88s -> 3.09s
      #    5k   3.09s -> 1.52s     50k   (not attempted before) -> 19.05s
      #
      # What remains at 10k+ is the per-move UPDATE and the hashing, which are linear and real; the
      # quadratic term is gone from the distinct-bytes case.
      #
      # HONEST REMAINING BOUND: a bucket of N byte-identical files still costs O(N) per probe, so a
      # library that is one file duplicated N times stays quadratic — measured all-identical, 2k
      # 2.36s -> 2.01s and 5k 12.59s -> 10.64s, i.e. barely improved. That is INHERENT to the
      # tie-break above, which must compare the old path against every identical candidate in order
      # to be deterministic; it is not an oversight, and removing it would trade a crash-free
      # guarantee for speed. The realistic shape is many small buckets, not one enormous one.
      def best_pairing(by_key, node)
        return nil if node.content_hash.blank?
        bucket = by_key[[ node.content_hash, node.size ]]
        return nil if bucket.nil? || bucket.empty?
        bucket.min_by { |o, _h| [ -common_prefix_len(node.storage_path, o.rel_path), o.rel_path ] }
      end

      def common_prefix_len(a, b)
        x = File.dirname(a.to_s).split("/")
        y = File.dirname(b.to_s).split("/")
        i = 0
        i += 1 while i < x.length && i < y.length && x[i] == y[i]
        i
      end

      def hash_for(o) = @identity.hash_for(o)
    end
  end
end
