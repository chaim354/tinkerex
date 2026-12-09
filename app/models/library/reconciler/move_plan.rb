module Library
  class Reconciler
    # Step 2, decide: which vanished nodes merely moved, by (content_hash, size). Writes nothing, so
    # Reconciler#call can show `doomed` to the mass-deletion guard while those nodes are still live.
    class MovePlan
      def initialize(identity)
        @identity = identity
      end

      # Returns [moves, doomed, leftovers]: the pairings, the vanished nodes nothing explained, and the
      # [observation, hash] pairs nothing claimed (for steps 3 and 4).
      #
      # Deciding is split from applying so the guard reads the real tombstone count, not the
      # rename-inflated upper bound.
      def call(vanished, unmatched)
        # filter_map: an unreadable new file has no hash, so it can be neither paired nor created (a node
        # with a nil content_hash has no preview key). The next pass indexes it.
        #
        # A dropped observation is never indexed at all, with no error and no log. That is acceptable only
        # because hash_for's nil is transient (a read error on a share). FileLayer::S3::ObjectIdentity is
        # total, never nil, so nothing from S3 reaches this branch; an observer whose identity could be
        # permanently nil would make files that never appear.
        candidates = unmatched.filter_map { |o| (h = hash_for(o)) && [ o, h ] }
        # Bucketed by the pairing key, so a vanished node probes only byte-identical candidates. `group_by`
        # preserves order, which #best_pairing's determinism relies on.
        by_key = candidates.group_by { |o, h| [ h, o.size ] }
        moves = []
        doomed = []
        claimed = {}.compare_by_identity

        vanished.each do |node|
          pair = best_pairing(by_key, node)
          if pair
            # Consumed from the bucket (no later node can pair with it) and marked in `claimed` (not a
            # leftover). Both by object identity: two candidates can be `==`, and `delete`/`reject` would then
            # drop the wrong one.
            o, hash = pair
            by_key[[ hash, o.size ]].delete_if { |c| c.equal?(pair) }
            claimed[pair] = true
            moves << [ node, o, hash ]
          else
            # Tombstone, never destroy: a project shows "file missing" instead of losing the attachment. A
            # move and an edit within one interval have nothing to pair on and degrade to delete + create, by
            # design.
            doomed << node
          end
        end

        # `candidates`, minus what pairing consumed, in its original order.
        [ moves, doomed, candidates.reject { |p| claimed.key?(p) } ]
      end

      private

      # Byte-identical files make pairing non-unique, so prefer the candidate sharing the longest
      # directory prefix with the old path, then lexical. Any deterministic answer beats a crash or a lost
      # file. Returns the [observation, hash] pair, or nil.
      #
      # Determinism rests on order, not on rel_path being unique: a bucket is the candidates' original
      # order and `min_by` returns the first minimum. Keep the path in the key: a key that ties often
      # makes the answer depend on an ordering nobody would think to check.
      #
      # A bucket of N identical files still costs O(N) per probe. That is inherent to a deterministic
      # tie-break; removing it trades the no-lost-file guarantee for speed.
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
