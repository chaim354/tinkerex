module Library
  class Reconciler
    # WHAT A FILE'S IDENTITY IS, AND WHETHER AN OBSERVATION CHANGES IT -- the content_hash steps 1
    # and 2 both turn on, taken verbatim from an observer that knows it and read from the bytes
    # (`root:`) or a test's `reader:` when it does not. The class header of Library::Reconciler is
    # the argument for the asymmetry; this is where it is applied.
    class Identity
      def initialize(root:, reader:)
        @root = root
        @reader = reader
      end

      # "This observation says nothing the node does not already record" — the incremental skip,
      # and the reason a 2TB archive is not re-read every pass. `mtime`/`size`/`content_hash` are
      # the node's plucked values; `o` is what the observer just saw.
      #
      # NO SUPPLIED IDENTITY (every share scan today): (mtime, size), exactly as before. A stat is
      # all the Scanner has, and asking for more would mean reading the bytes — which is the cost
      # this skip exists to avoid. Bit-for-bit the 2a behavior, and pinned as such by a test.
      #
      # A SUPPLIED IDENTITY additionally has to match. The observer already knows it and comparing
      # it costs nothing (no read, no reader), so refusing to look at it would be a choice to be
      # wrong for free — and on S3 it is the difference that matters: `last_modified` is
      # SECOND-granularity, so an edit landing inside the same second as the last one, at the same
      # size, is invisible to (mtime, size) and would be skipped forever. Comparing the identity
      # closes that window exactly.
      #
      # Why the (mtime, size) half still applies when an identity IS supplied — a deliberate
      # departure from the plan, which said the skip should compare identity INSTEAD. Identical
      # bytes re-uploaded under a new `last_modified` (a copy, a re-sync, a lifecycle transition)
      # change the mtime and nothing else. Comparing identity alone would skip that and leave
      # nodes.mtime stale forever — the UI's date, permanently wrong, for no gain. Falling through
      # costs one SELECT and one UPDATE for an event that is rare, and costs the no-op scan nothing
      # at all: unchanged bytes at an unchanged mtime still skip here, before the row is loaded.
      # This can never skip something the plan's version would have applied — it only applies more.
      # (It does assume an observer's mtime is STABLE for an unmodified entry. One that stamped the
      # clock instead would turn every no-op scan into a full write pass — slow, not wrong, and it
      # would be a broken observer either way. S3's last_modified is stable.)
      def unchanged?(o, mtime, size, content_hash)
        return false if o.content_hash && o.content_hash != content_hash
        mtime == o.mtime && size == o.size
      end

      # Hash on demand — only for a file whose (path, mtime, size) says it actually changed, and
      # only for an observer that does not already know the answer.
      #
      # An observation that CARRIES its identity is taken verbatim and the reader is never called.
      # That is not an optimization: an S3 lister gets the identity free in the listing, so "saving"
      # a read here would mean downloading the object to recompute something we were handed — a full
      # egress of the bucket on first scan. The value is opaque (a share's bare SHA-256 hex; S3's
      # namespaced md5:/sha256:/etag:) and only ever compared for equality — see Library::Observation.
      #
      # The filesystem path goes through Digest::SHA256.file (streaming: a 2GB STEP file must not
      # be read into memory to be hashed). Returns nil when the bytes cannot be read; every caller
      # treats nil as "skip this file", never as "this file is gone". A permission blip, a stale
      # NFS handle, or an unmounted subtree must never tombstone anything.
      def hash_for(o)
        return o.content_hash if o.content_hash
        return Digest::SHA256.hexdigest(@reader.call(o.rel_path)) if @reader
        Digest::SHA256.file(@root.join(o.rel_path)).hexdigest
      rescue SystemCallError => e
        Rails.logger.warn("library reconcile: cannot hash #{o.rel_path.inspect}: " \
                          "#{e.class} (#{e.message}) — skipping, not tombstoning")
        nil
      end
    end
  end
end
