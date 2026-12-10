module Library
  # Lists an S3-backed library's bucket and hands what it saw to the Reconciler.
  #
  # A sibling of Library::Scanner, not a subclass: the Scanner is all filesystem, and what is shared
  # is the decider (Library::Reconciler, where every move-pairing and guard decision lives), the
  # vocabulary (Library::Observation) and the skip-list constants. A second reconciler would be a
  # second home for every bug in the first (§14b).
  #
  # What is different here:
  #   1. A listing is not a snapshot (#paginate). A failed page is a well-formed lie that reads as a
  #      mass deletion, so the listing is complete or the scan aborts.
  #   2. S3 has no directories (#observe, #dir_chain). The tree is synthesized from key prefixes.
  #   3. Identity is free (#file_observation). The ETag is in the listing, so every observation
  #      carries its own content_hash and the Reconciler never reads an object.
  class S3Observer
    # The Reconciler requires a `root:` or a `reader:`, and this observer needs neither, because every
    # observation carries its content_hash. Rather than weaken the Reconciler's check, pass a reader
    # that raises: a live assertion that no object is ever downloaded to be hashed. Reaching it means
    # FileLayer::S3::ObjectIdentity returned nil, which it must never do; the alternative to the raise
    # is a silent, billed full egress of the bucket. test/models/file_layer/s3_test.rb's `scan!` uses
    # the same lambda on purpose.
    NEVER_READ = lambda do |rel|
      raise "Library::S3Observer supplies every content_hash from the listing, so the Reconciler " \
            "must never read an object to hash it (asked for #{rel.inspect}). Reaching this means " \
            "an observation carried a nil identity — FileLayer::S3::ObjectIdentity is total and " \
            "must never return one."
    end

    # Mirrors Scanner.call, including returning the observer so Library::ScanJob can ask
    # #unreadable_dirs.
    # Spelled `call` so the two observers are run by one name, whichever a caller holds.
    def self.call(user, adapter:, max_delete_pct: nil)
      new(user, adapter:, max_delete_pct:).tap(&:call)
    end

    # `adapter` is a configured FileLayer::S3, which owns the client, bucket and prefix, so the observer
    # and the adapter address the same keyspace. A second client built from ENV would be a second copy
    # of the config. `max_delete_pct` is forwarded for the Scanner's reason.
    def initialize(user, adapter:, max_delete_pct: nil)
      @user = user
      @adapter = adapter
      @max_delete_pct = max_delete_pct
    end

    # Always empty, and that is an honest claim. On a share a listing failure is subtree-scoped, so the
    # Scanner can name what it could not see. A page boundary is an arbitrary key range with nothing to
    # name, so #paginate either completes ([] is literally true) or raises (nothing is reconciled).
    #
    # Never report the gap as `["."]`: the Reconciler reads that as "root unlisted", excludes every
    # path, and the guard returns early on a zero denominator, silently no-opping the reconcile.
    # A method so ScanJob can ask either observer the same question.
    def unreadable_dirs = []

    def call
      # `observe` before `unreadable_dirs`, mirroring Scanner#call.
      observations = observe
      Library::Reconciler.new(@user, observations:, unreadable_dirs:, max_delete_pct: @max_delete_pct,
                                     reader: NEVER_READ).call
    end

    # Public, so it can be tested against a stubbed client with no database.
    #
    # Returns dirs first, then files. Nothing depends on that order: the Reconciler sorts dirs itself.
    def observe
      files = []
      dirs  = Set.new
      unpairable = 0

      each_object do |rel, obj, dir_marker|
        # A repo is one dir node and no files, and here the dir node has to be invented: S3 has no
        # directories, so the `.git` marker exists only as a prefix of the keys being dropped. Record it,
        # or the working-tree question has a different answer on s3 (§14a). Library::RepoMetadata owns the
        # strictly-beneath question; an object exactly at the marker path is a `gitdir:` pointer and falls
        # through as a file.
        #
        # Skipped here, so it can never be tombstoned, and the marker it hangs off is observed every pass.
        # Not in #indexable?, because this skip must record the prefix before dropping the key.
        #
        # Before the directory-marker branch, and the order is load-bearing: a zero-byte folder object
        # inside the repo (`firmware/.git/objects/`) would otherwise merge a dir node beneath `.git`.
        if Library::RepoMetadata.internal?(rel)
          dirs.merge(dir_chain(Library::RepoMetadata.marker_prefix(rel)))
          next
        end

        if dir_marker
          # A directory-marker object is positive evidence of a directory, including an empty one nothing
          # else would reveal, so it becomes a dir observation.
          dirs.merge(dir_chain(rel))
          next
        end

        o = file_observation(rel, obj)
        unpairable += 1 unless FileLayer::S3::ObjectIdentity.content_determined?(o.content_hash)
        files << o

        parent = File.dirname(rel)
        dirs.merge(dir_chain(parent)) unless parent == "."
      end

      warn_unpairable(unpairable)
      # One rel_path must not produce both a file and a dir observation. A flat keyspace permits `cad`
      # and `cad/x.stl` together; `rel_path` is the Reconciler's key, and it cannot tell a contradiction
      # from two entries. Left in, every pass churns writes forever and leaves `cad/x.stl` parented to a
      # tombstoned dir node. It must be resolved here.
      #
      # The file goes, not the dir: dropping the dir would parent every descendant to a file node. The
      # object at `cad` is then not indexed at all, which is why it warns.
      shadowed, files = files.partition { |o| dirs.include?(o.rel_path) }
      warn_shadowed_by_dir(shadowed)
      dir_observations(dirs) + files
    end

    private

    # Once per scan, with a count and a sample, never per object: a bucket can hold millions. warn,
    # because an object the user can see has no node and nothing else would say so.
    def warn_shadowed_by_dir(shadowed)
      return if shadowed.empty?

      sample = shadowed.first(3).map { |o| o.rel_path.inspect }.join(", ")
      Rails.logger.warn(
        "library s3 scan: #{shadowed.size} object(s) share a key with a directory prefix in this " \
        "bucket (#{sample}#{'...' if shadowed.size > 3}) — S3's keyspace is flat, so `cad` and " \
        "`cad/x.stl` can both exist, but a library path is one or the other. The directory wins " \
        "(its children need it as their parent) and these objects are NOT indexed: they will not " \
        "appear in the library until they are renamed or the colliding prefix is emptied."
      )
    end

    # An `etag:` identity is not content-determined, so moving that object does not pair: it becomes a
    # delete plus a create and every attachment re-points to a new node_id. That is the safe direction
    # (a missed rename, never a wrong pairing), but silent, hence this warning.
    #
    # A zero is not a guarantee: an SSE-KMS object's 32-hex ETag is not its MD5 but takes the `md5:`
    # rung, so a fully-KMS bucket reads zero while no move pairs.
    #
    # Advisory only: it neither raises nor skips. Once per scan, never per object.
    def warn_unpairable(count)
      return if count.zero?

      Rails.logger.warn(
        "library s3 scan: #{count} object(s) in this bucket have no content-determined identity " \
        "(a multipart ETag, or an ETag this store computes some other way) — moving or renaming " \
        "them will not be paired, so each one becomes a delete plus a create and any project " \
        "attachment, BOM link or tag on it re-points to the new file. Every other operation is " \
        "unaffected."
      )
    end

    # Complete or abort, and the method most likely to be "simplified" into a data-loss bug.
    #
    # A failed page does not produce an error, it produces a well-formed listing that looks like the
    # user deleted much of their library. The mass-deletion guard is no backstop: it trusts its input,
    # and a listing that dies on the last page loses a small share, stays under the threshold, and is
    # tombstoned silently (§14b).
    #
    # Raises Scanner::UnsafeScan, the same refusal as a missing share root. ScanJob has no retry_on for
    # it, so it surfaces as one failed execution per scheduled run.
    def paginate
      token = nil
      loop do
        resp = list_page(token)
        resp.contents.each { |obj| yield obj }

        break unless resp.is_truncated

        token = resp.next_continuation_token
        # Truncated with no token is an incomplete listing and takes the same exit as a failed page. Real
        # S3 cannot do this; an S3-compatible store can.
        if token.blank?
          raise Scanner::UnsafeScan,
                "the S3 listing reports more results but returned no continuation token — the " \
                "listing is incomplete and reconciling it would read as a mass deletion. Refusing."
        end
      end
    end

    def list_page(token)
      @adapter.client.list_objects_v2(
        bucket: @adapter.bucket, prefix: @adapter.listing_prefix, continuation_token: token
      )
    rescue ::Aws::S3::Errors::ServiceError, ::Seahorse::Client::NetworkingError => e
      # Every listing failure aborts, with no allowlist: an S3-compatible store may emit codes AWS never
      # will, so the default must be the safe answer, "reconcile nothing". e.class is in the message
      # because an SDK error's `message` does not name the failure.
      raise Scanner::UnsafeScan,
            "the S3 listing failed partway through (#{e.class}: #{e.message}) — a partial listing " \
            "is indistinguishable from a mass deletion, so nothing was reconciled. Refusing."
    rescue ArgumentError, EncodingError => e
      # A non-UTF-8 key arrives as a crash, not as data: aws-sdk-s3 force-encodes the whole response
      # body and raises ArgumentError before the parser runs, so the page is lost before #utf8_key can
      # skip the key. EncodingError is the same event from the stubbed client. Either way the page is
      # gone, so refuse.
      #
      # Scoped to the client call alone, never the processing loop, so it cannot relabel a bug in our
      # own code as a refusal.
      raise Scanner::UnsafeScan,
            "the S3 listing could not be decoded (#{e.class}: #{e.message}) — one or more keys in " \
            "this bucket are not valid UTF-8, which aws-sdk-s3 raises on before the listing can be " \
            "read. Nothing was reconciled. Refusing."
    end

    # Yields [rel_path, object, dir_marker?] for every key this library indexes. Every skip lives here:
    # a key skipped in the observer never reaches `vanished_paths`, so it can never be tombstoned.
    def each_object
      paginate do |obj|
        rel = relative_key(obj.key)
        next if rel.nil?

        # A directory-marker object: the console makes a "folder" as a zero-byte object with a trailing
        # slash (`cad/`). Emitted as a file it becomes a phantom file node `cad` beside the real dir node,
        # in every browse view, forever.
        dir_marker = rel.end_with?("/")
        rel = rel.delete_suffix("/") if dir_marker
        next unless indexable?(rel)

        yield rel, obj, dir_marker
      end
    end

    # The inverse of FileLayer::S3#key_for_rel. `listing_prefix` (with its trailing slash) is the
    # adapter's, so "cad" never matches "cadence/". The prefix check repeats the listing's filter rather
    # than trusting a third-party store with the shape of our keys.
    def relative_key(key)
      key = utf8_key(key)
      return nil if key.nil?

      return key if listing_prefix.nil?
      return nil unless key.start_with?(listing_prefix)
      key.delete_prefix(listing_prefix)
    end

    # A key whose bytes are not UTF-8. Returns the key as a UTF-8 String, or nil to skip it. One such
    # key reaching the database would raise outside every rescue and, with no transaction, kill every
    # pass at the same entry.
    #
    # `valid_encoding?` alone is not enough: an ASCII-8BIT string is always valid, so a binary-tagged
    # key would pass straight into storage_path. Ask the bytes as UTF-8, and re-tag survivors.
    #
    # Skip rather than scrub: a scrubbed key no longer addresses the object. Through aws-sdk-s3 this
    # is unreachable today (#list_page), but `client:` is an injection seam and S3-compatible stores
    # need not hold keys to Unicode.
    def utf8_key(key)
      key = key.to_s
      key = key.dup.force_encoding(Encoding::UTF_8) unless key.encoding == Encoding::UTF_8
      return key if key.valid_encoding?

      Rails.logger.warn("library s3 scan: skipping #{key.scrub.inspect} — the key is not valid UTF-8")
      nil
    end

    # Can this relative key be a path in the tree at all?
    def indexable?(rel)
      # The prefix itself as a marker object: the library root, not an entry in it.
      return false if rel.empty?

      # `-1` keeps trailing empties, so "a/" splits to ["a", ""]; the default would drop exactly the
      # segment being looked for.
      segs = rel.split("/", -1)

      # Not a tree path. "cad//x.stl" is a valid key, but its dirname "cad/" would mint the same phantom
      # dir node the trailing-slash rule prevents. "." and ".." are also refused by
      # FileLayer::S3#key_for_rel, so indexing them would make a file that can never be opened.
      if segs.any? { |s| s.empty? || s == "." || s == ".." }
        Rails.logger.warn("library s3 scan: skipping #{rel.inspect} — the key is not addressable " \
                          "as a path (an empty, \".\" or \"..\" segment)")
        return false
      end

      # Never index the trash: deleted files would be re-indexed as new ones. Root-anchored, so a nested
      # `cad/.trash` is the user's own. Scanner::TRASH_PREFIX, never a second literal: this skip and
      # FileLayer::S3's guard are one fact. No log: routine on every scan.
      #
      # Scanner::TEMP_PREFIX is deliberately not skipped: S3#write is atomic and writes no temp key, and
      # skipping it would make a user's legitimately named `.maker-tmp-x` object invisible.
      return false if segs.first == Library::Scanner::TRASH_PREFIX

      # OS clutter, via the same Library::OsClutter predicate FileLayer::S3#observable! refuses on, at any
      # depth. Skipped here so it is never tombstoned. No log: routine noise.
      return false if Library::OsClutter.ignore?(rel)

      true
    end

    def file_observation(rel, obj)
      Library::Observation.new(
        rel_path: rel, size: obj.size, dir: false, mtime: nanos(obj.last_modified),
        # The ETag only, never a HEAD: a scan of a large bucket costs its listings and nothing else, where
        # a HEAD would cost a billed request per object every scan. A listing never carries a checksum
        # value, so the `sha256:` rung is unreachable here; this reaches `md5:` and `etag:`.
        #
        # LIBRARY_S3_HEAD_FOR_CHECKSUM is not implemented: an observer cannot know which objects are new,
        # so a HEAD here would be per object per scan, not once (§14a).
        content_hash: FileLayer::S3::ObjectIdentity.for(etag: obj.etag)
      )
    end

    # A synthesized directory has no size and no mtime, both deliberately nil. `size` matches the
    # Scanner. `mtime` diverges: S3 has no directory mtime, and every invention is worse (0 renders as
    # 1970; the newest child's mtime would rewrite the dir row on every child edit). `nodes.mtime` is
    # nullable and the views render nil. Reconciler#unchanged_dir? exists because of this nil.
    def dir_observations(dirs)
      dirs.sort_by { |rel| rel.count("/") }
          .map { |rel| Library::Observation.new(rel_path: rel, size: nil, mtime: nil, dir: true) }
    end

    # Every ancestor prefix of a directory path, shallowest first: "cad/brackets" -> ["cad",
    # "cad/brackets"]. The whole tree in `nodes` is synthesized from this; in a flat keyspace a prefix
    # exists exactly when a key has it.
    def dir_chain(dir_rel)
      parts = dir_rel.split("/")
      parts.each_index.map { |i| parts[0..i].join("/") }
    end

    def listing_prefix = @adapter.listing_prefix

    # last_modified is a second-granularity Time; nodes.mtime is unix nanoseconds, and adapters must
    # convert. This must match FileLayer::S3#nanos exactly, or every file the adapter writes looks
    # changed on the next scan.
    def nanos(time) = time.to_i * 1_000_000_000 + time.nsec
  end
end
