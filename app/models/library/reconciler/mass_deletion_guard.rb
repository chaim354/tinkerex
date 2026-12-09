module Library
  class Reconciler
    # The mass-deletion guard: may a pass that would tombstone `doomed_count` of `observable_count`
    # files go ahead? It counts nothing itself. Reconciler#call hands it both numbers after
    # move-pairing and before the first destructive write.
    class MassDeletionGuard
      def initialize(unreadable_dirs:, max_delete_pct:)
        @unreadable_dirs = unreadable_dirs
        @max_delete_pct = max_delete_pct
      end

      # An unmounted NAS, a wrong LIBRARY_PATH and a half-mounted share all look like "the user deleted
      # everything", and those tombstones reach every project attachment.
      #
      # `doomed_count` is the post-pairing count, never vanished_paths. Guarding the upper bound would
      # count every rename as a deletion and refuse the reorganizations the pairing exists for (§14b).
      #
      # The denominator is the observable library: unreadable regions are excluded from both sides, so
      # they cannot dilute the percentage until a real mass deletion slips under it.
      #
      # A percentage has no floor, so a 3-file library losing one file refuses. Accepted: an absolute
      # floor would blind the guard to the unmount of a small library, the thing it is here to stop.
      #
      # Files only: directory tombstones are in neither number. Reaching a dir-only tombstone needs a
      # library with no files at all, and ensure_dirs revives the directory with its node_id on the next
      # pass; no attachment points at a dir node.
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

      # A refusal should diagnose itself: unreadable directories are usually the whole explanation for a
      # half-mounted share, and the operator cannot otherwise know the fraction was computed over a
      # reduced population.
      def unreadable_note
        return "" if @unreadable_dirs.empty?
        " #{@unreadable_dirs.size} directories were unreadable and excluded " \
          "(#{@unreadable_dirs.first(3).map(&:inspect).join(', ')}#{'...' if @unreadable_dirs.size > 3})."
      end

      # Read per call, never frozen at class load: the refusal names this variable as the way out, and a
      # value fixed at boot would make that advice false inside a running process.
      def max_delete_pct
        @max_delete_pct ||
          Integer(ENV.fetch("LIBRARY_SCAN_MAX_DELETE_PCT", DEFAULT_MAX_DELETE_PCT.to_s))
      end
    end
  end
end
