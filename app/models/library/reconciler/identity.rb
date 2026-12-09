module Library
  class Reconciler
    # A file's identity, and whether an observation changes it: the content_hash steps 1 and 2 turn
    # on, taken verbatim from an observer that knows it, otherwise read from the bytes (`root:`) or a
    # test's `reader:`. Library::Reconciler's header gives the reason for the asymmetry.
    class Identity
      def initialize(root:, reader:)
        @root = root
        @reader = reader
      end

      # The incremental skip: "this observation says nothing the node does not already record".
      # `mtime`/`size`/`content_hash` are the node's plucked values; `o` is what the observer saw.
      #
      # Without a supplied identity (a share scan) this is (mtime, size): reading the bytes is the cost
      # the skip exists to avoid.
      #
      # A supplied identity must also match. It is free to compare, and on S3 `last_modified` has
      # one-second granularity, so a same-size edit within the same second is invisible to (mtime, size).
      #
      # (mtime, size) still applies when an identity is supplied: identical bytes re-uploaded under a new
      # `last_modified` must still update nodes.mtime. This assumes an observer's mtime is stable for an
      # unmodified entry.
      def unchanged?(o, mtime, size, content_hash)
        return false if o.content_hash && o.content_hash != content_hash
        mtime == o.mtime && size == o.size
      end

      # Hash on demand, only for a file the skip says changed. An observation carrying its identity is
      # returned verbatim and the reader is never called: on S3 a read would mean downloading the object.
      #
      # Streams via Digest::SHA256.file, so a large file is never read into memory. Returns nil when the
      # bytes cannot be read, and every caller treats nil as "skip", never as "gone": a permission blip
      # or an unmounted subtree must never tombstone anything.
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
