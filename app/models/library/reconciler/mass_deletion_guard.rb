module Library
  class Reconciler
    # THE MASS-DELETION GUARD, on its own so its one question has one home: may a pass that would
    # tombstone `doomed_count` of `observable_count` files go ahead? It counts nothing itself --
    # Reconciler#call hands it both numbers, AFTER move-pairing has settled the doomed set and
    # BEFORE the first destructive write, and that order is #call's to keep (see the comment there).
    class MassDeletionGuard
      def initialize(unreadable_dirs:, max_delete_pct:)
        @unreadable_dirs = unreadable_dirs
        @max_delete_pct = max_delete_pct
      end

      # Refuse to reconcile a pass that would tombstone an implausible share of the library. An
      # unmounted NAS, a wrong LIBRARY_PATH, and a half-mounted share all look identical to "the
      # user deleted everything" — and those tombstones propagate to every project attachment.
      # Immich, Photoprism and Plex each learned this one the hard way (spec §6).
      #
      # `doomed_count` is the POST-pairing count — what would actually be tombstoned — never
      # vanished_paths. Guarding the upper bound would count every rename as a deletion and refuse
      # any reorganization above the threshold, which is precisely the thing this phase exists to
      # survive: the headline case (one file moved to a new folder) is a 100% "vanish" and a 0%
      # deletion.
      #
      # The denominator is the OBSERVABLE library, not the whole of it. A large unreadable region
      # would otherwise dilute the percentage until a genuine mass deletion slipped under it (5 of
      # the only 5 readable files gone reading as 4.8% of 105).
      #
      # KNOWN TRADE: a percentage has no floor, so a 3-file library loses a file at 33% and the
      # scan refuses until the operator raises the threshold. Small libraries are not the use case
      # this backend is for (a NAS archive is), and an absolute floor would blind the guard to the
      # unmount of a small library — which is the one thing it is here to stop. Stated so a future
      # floor has to argue with this paragraph rather than quietly widen the hole.
      #
      # SCOPE: this guards FILES only — tombstone_vanished_dirs is in neither the numerator nor the
      # denominator, even though #call tombstones directories too. Deliberate, and the window is
      # narrow and self-healing: reaching a dir-only tombstone requires observable_count to be zero
      # (a library of directories and no files) with the root present but empty, and ensure_dirs
      # revives a tombstoned directory by storage_path with its original node_id on the next pass.
      # No attachment points at a dir node. Threading dirs into both sides would disturb the
      # numerator/denominator symmetry for a low payoff; it belongs with Phase 2b, whose write path
      # would add a second producer of observations. Stated so that work argues with this position
      # rather than discovering the gap.
      def check!(doomed_count, observable_count)
        return if doomed_count.zero? || observable_count.zero?

        pct = (doomed_count.to_f / observable_count) * 100
        return if pct <= max_delete_pct

        raise Library::Scanner::UnsafeScan,
              "scan would tombstone #{doomed_count}/#{observable_count} observable files " \
              "(#{pct.round(1)}% > #{max_delete_pct}%).#{unreadable_note} Refusing — is the share " \
              "mounted? Set LIBRARY_SCAN_MAX_DELETE_PCT to override."
      end

      private

      # A refusal should diagnose itself. "N directories were unreadable" is usually the whole
      # explanation for a half-mounted share, and those subtrees are excluded from BOTH sides of
      # the fraction above — so without this the operator sees a percentage computed over a
      # population they have no way to know was reduced.
      def unreadable_note
        return "" if @unreadable_dirs.empty?
        " #{@unreadable_dirs.size} directories were unreadable and excluded " \
          "(#{@unreadable_dirs.first(3).map(&:inspect).join(', ')}#{'...' if @unreadable_dirs.size > 3})."
      end

      # Read PER CALL, not frozen into a constant at class load: the raise above names this
      # variable as the operator's way out, and a value fixed at boot makes that advice false
      # inside a running process (and unreachable from a test, which is how an escape hatch rots
      # shut). One ENV fetch per scan — not per file — costs nothing.
      def max_delete_pct
        @max_delete_pct ||
          Integer(ENV.fetch("LIBRARY_SCAN_MAX_DELETE_PCT", DEFAULT_MAX_DELETE_PCT.to_s))
      end
    end
  end
end
