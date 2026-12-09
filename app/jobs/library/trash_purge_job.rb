module Library
  # Purges trash entries past the retention window. `delete` on a scanned backend moves the bytes to
  # `.trash/<node_id>/<name>` rather than unlinking them, so this job is what reclaims the space.
  #
  # Two reapers, because the age lives in a different place on each:
  #   share: the entry directory's mtime, stamped by Share#delete and untouched afterwards.
  #   s3:    `.trash/<node_id>/` is a key prefix with no mtime of its own, so the age comes from its
  #          objects' last_modified, and an entry is purged only when every object is past the window.
  # No `trashed_at` column: the store already records the age, and share/s3 are current-state only.
  #
  # The node row is never destroyed, only its bytes: the row is what lets a project say "file
  # missing" instead of an attachment silently vanishing.
  class TrashPurgeJob < ApplicationJob
    queue_as :background

    # Inert: this job purges by age and never looks a node up. Kept so that stays deliberate.
    discard_on ActiveRecord::RecordNotFound

    DEFAULT_TRASH_DAYS = 30

    # The backend gate lives on purge_all! (the schedule), not here (a command), as in ScanJob.
    #
    # `trash_days` is required so LIBRARY_TRASH_DAYS is read in one place (.configured_trash_days), not
    # a second time here.
    #
    # `root:` is optional for ScanJob's reason: a share path is safe to serialize into the queue
    # database; an s3 target is a bucket plus credentials and must never be. Omitted means this
    # deployment's library.
    def perform(root: nil, trash_days:)
      # 0 or negative means keep forever (LIBRARY_TRASH_DAYS). Without this guard the cutoff would be now
      # or the future and the whole trash would be purged. It runs before any store work: a keep-forever
      # library is not even listed.
      return if trash_days <= 0

      cutoff = Time.current - trash_days.days
      return purge_share!(Pathname.new(root), cutoff) if root

      # An adapter with no reaper raises rather than being skipped: a silent skip looks like a working
      # trash, a raise is a failed job naming the class.
      adapter = FileLayer.current
      case adapter
      when FileLayer::Share then purge_share!(adapter.root, cutoff)
      when FileLayer::S3    then purge_s3!(adapter, cutoff)
      else
        raise ArgumentError,
              "#{adapter.class} has no trash for this job to purge. Chunk-mode deletes are " \
              "tombstones, and their bytes are reclaimed by the refcount GC (Sync::Gc) and " \
              "Sync::ChunkReaper, not by this job."
      end
    end

    private

    def purge_share!(root, cutoff)
      trash = root.join(Library::Scanner::TRASH_PREFIX)
      # No trash yet is the normal state of a fresh library, and Dir.children raises ENOENT without it.
      return unless trash.directory?

      purged = 0
      # Only entry directories are removed, never `.trash` itself. Share#library_present? reads an empty
      # root as an unmounted NAS, so removing `.trash` from a library holding only trash would turn
      # undelete's terminal NotFound into a retryable FetchError (§14a).
      Dir.children(trash.to_s).each do |entry|
        dir = trash.join(entry)
        begin
          # `<` cutoff: older than the window. `dir.directory?` also skips a stray file rather than letting it
          # derail the sweep.
          next unless dir.directory? && dir.mtime < cutoff
          # By age, never by row: an entry whose node was hard-deleted or belongs to another user is just an
          # aged directory. A lookup would crash, or with discard_on, skip the purge and leak the bytes.
          FileUtils.remove_entry(dir)
          purged += 1
        rescue SystemCallError => e
          # One unpurgeable entry must not abort the sweep or fail the job; the next run picks it up.
          Rails.logger.warn("Library::TrashPurgeJob: cannot purge #{entry.inspect}: " \
                            "#{e.class} (#{e.message})")
        end
      end
      purged
    end

    # An entry is purged only if every object under it is past the window. An entry is one
    # user-visible file, and purging on the oldest object would delete bytes still inside the
    # recoverable window, with no version to restore. A mixed entry waits for the next run.
    #
    # List to completion first, delete only after. A partial listing could show an entry's aged object
    # while the page with its fresh sibling never arrives, so a failed page aborts before anything is
    # deleted. Entries are grouped after listing, never as keys stream: S3-compatible stores are not
    # bound to list keys sorted, and grouping on the fly would split entries on one that does not.
    def purge_s3!(adapter, cutoff)
      prefix = "#{adapter.listing_prefix}#{Library::Scanner::TRASH_PREFIX}/"
      entries = Hash.new { |h, k| h[k] = [] }

      list_trash(adapter, prefix) do |obj|
        # The first segment after `.trash/` is the node_id the entry is keyed by.
        rest = obj.key.delete_prefix(prefix)
        node_id, sep, _name = rest.partition("/")
        # No separator means a key at `.trash/` itself, in practice a directory-marker object. It must not
        # become an entry named "", whose "every object is aged" would be vacuously true.
        next if sep.empty? || node_id.empty?

        entries[node_id] << obj
      end

      purged = 0
      entries.each do |node_id, objects|
        # `all?` is vacuously true for an empty list, which is why an entry is only ever created above by a
        # real object.
        next unless objects.all? { |o| o.last_modified < cutoff }

        begin
          # By age, never by row, as in the share reaper.
          objects.each { |o| adapter.client.delete_object(bucket: adapter.bucket, key: o.key) }
          purged += 1
        rescue ::Aws::S3::Errors::ServiceError, ::Seahorse::Client::NetworkingError => e
          # One entry that will not delete must not abort the sweep or fail the job. A half-deleted entry is
          # safe to leave: the next run re-lists it, and the remaining objects are still aged.
          Rails.logger.warn("Library::TrashPurgeJob: cannot purge #{node_id.inspect}: " \
                            "#{e.class} (#{e.message})")
        end
      end
      purged
    end

    # Complete or nothing. FetchError (transient) rather than Scanner::UnsafeScan, which is a statement
    # about the catalog and means nothing to a reaper. Nothing was purged; the schedule is the retry.
    # e.class is in the message because an SDK error's `message` does not name the failure.
    def list_trash(adapter, prefix)
      token = nil
      loop do
        resp = adapter.client.list_objects_v2(bucket: adapter.bucket, prefix:,
                                              continuation_token: token)
        resp.contents.each { |obj| yield obj }
        break unless resp.is_truncated

        token = resp.next_continuation_token
        # Truncated with no token: raise, never break. A `break` here is exactly the partial listing this
        # method refuses. Real S3 cannot do this, but an S3-compatible store can.
        if token.blank?
          raise FileLayer::FetchError,
                "the S3 trash listing reports more results but returned no continuation token — " \
                "the listing is incomplete, so nothing was purged."
        end
      end
    rescue ::Aws::S3::Errors::ServiceError, ::Seahorse::Client::NetworkingError, ArgumentError,
           EncodingError => e
      # ArgumentError/EncodingError: a non-UTF-8 key makes `list_objects_v2` itself raise. Trash keys
      # carry the user's own file names, so this is reachable.
      raise FileLayer::FetchError,
            "the S3 trash listing failed partway through (#{e.class}: #{e.message}) — a partial " \
            "listing can hide an entry's freshest object and make it look purgeable, so nothing " \
            "was purged."
    end

    # The gate asks a capability, never a class: a class check answers false for any backend it has
    # not heard of, and a trash that is never purged looks like a working one until storage runs out.
    #
    # `scannable?` gates a trash purge because it is one fact: a backend is scanned because its bytes
    # live in storage the user also writes to, which is also why its delete must be a move into a
    # `.trash` region that something then has to reclaim. A future scannable backend with no trash is
    # caught by #perform, which raises on an adapter it has no reaper for.
    def self.purge_all!
      adapter = FileLayer.current
      return unless adapter.capabilities.scannable?
      # Not while the library folder is unconfirmed: there is no library whose trash this would be.
      return if Tinkerex::LibraryRoot.pending?

      # Share names its root (.to_s: ActiveJob cannot serialize a Pathname); s3 names nothing, as in
      # ScanJob.enqueue_for.
      #
      # Not fanned out per user: `.trash` is one region per library, keyed by node_id, so one job purges
      # it all.
      args = adapter.is_a?(FileLayer::Share) ? { root: adapter.root.to_s } : {}
      perform_later(trash_days: configured_trash_days, **args)
    end

    # The one reader of LIBRARY_TRASH_DAYS. Read per call, never frozen into a constant at load, so a
    # change to ENV after boot (or in a test) takes effect.
    #
    # Raises on a typo rather than defaulting: falling back to 30 on a value meant as something else
    # is how a "keep forever" config starts deleting files. The message names the variable, which
    # Integer's own error does not.
    def self.configured_trash_days
      raw = ENV.fetch("LIBRARY_TRASH_DAYS", DEFAULT_TRASH_DAYS.to_s)
      Integer(raw)
    rescue ArgumentError, TypeError
      raise ArgumentError, "LIBRARY_TRASH_DAYS must be a whole number of days " \
                           "(#{DEFAULT_TRASH_DAYS} by default, 0 = never purge), got #{raw.inspect}"
    end
    private_class_method :configured_trash_days
  end
end
