module Library
  # Walks a share-backed library's root and hands what it saw to the Reconciler. This observes;
  # Library::Reconciler decides (§14b). An Observation carries only what a stat gives, so the
  # Reconciler can skip unchanged files without opening them.
  #
  # The walk is hand-rolled on purpose. `Pathname#find` defaults to `ignore_error: true`, which
  # silently drops an unreadable directory's whole subtree, and for a walk that feeds a tombstoner
  # "could not read it" rendering as "it is not there" is the mass-deletion bug itself. Every error
  # decision here is explicit and local.
  class Scanner
    # A scan whose input is not trusted enough to act on: a missing root (here) or a pass that would
    # tombstone an implausible share of the library (the Reconciler). One class, because to an operator
    # and a caller they are the same event: the scan refused; retry later.
    UnsafeScan = Class.new(StandardError)

    # Never index the trash: deleted files would be re-indexed as new ones. Root-anchored; the entry is
    # skipped and never descended.
    TRASH_PREFIX = ".trash".freeze

    # Never index Share#write's in-flight temp file. A scan landing mid-write would index torn bytes
    # that then vanish on rename; the torn hash can never pair with the finished file, so the ghost's
    # tombstone trips the mass-deletion guard and the library refuses every scan from then on (§14b,
    # the skip-list blind spot).
    #
    # Matched by prefix (the suffix is random) and at any depth (a write into `cad/` puts its temp file
    # there). Share#write reads this constant; two copies that drift would bring the wedge back.
    TEMP_PREFIX = ".maker-tmp-".freeze

    # Alias of Library::Observation. This observer never supplies `content_hash`: a stat cannot know it,
    # and reading bytes is the cost the lazy hash avoids.
    Observation = Library::Observation

    # Returns the scanner, not the reconcile's result, so a caller can ask #unreadable_dirs: the
    # operator signal for a half-mounted NAS when the guard does not trip.
    # Spelled `call`: it is #call with the build in front. Library::ScanJob builds with `.new` instead.
    def self.call(user, root:, max_delete_pct: nil) = new(user, root:, max_delete_pct:).tap(&:call)

    # `max_delete_pct` overrides the mass-deletion threshold for this scan; nil (production) means
    # LIBRARY_SCAN_MAX_DELETE_PCT. Forwarded because the Scanner is what constructs the Reconciler.
    def initialize(user, root:, max_delete_pct: nil)
      @user = user
      @root = Pathname.new(root).expand_path
      @max_delete_pct = max_delete_pct
      @unreadable_dirs = []
    end

    # Directories the walk could not list. Not "empty": their subtrees are absent only because we could
    # not look. #call hands this to the Reconciler, which excludes those subtrees from what it may
    # tombstone and from both sides of the mass-deletion guard.
    attr_reader :unreadable_dirs

    # The missing-root check is load-bearing: #each_child rescues ENOENT silently, so a missing root
    # would yield no observations and no unreadable dirs, indistinguishable from an empty library.
    def call
      raise UnsafeScan, "library root #{@root} is missing" unless @root.directory?

      # `observe` fills unreadable_dirs, so it must run first.
      observations = observe
      # unreadable_dirs travels with the observations: the Reconciler must not tombstone on absence
      # where we could not look.
      Library::Reconciler.new(@user, observations:, unreadable_dirs:, root: @root,
                                     max_delete_pct: @max_delete_pct).call
    end

    # Walk the tree and return one Observation per entry. Public so it can be tested with a tmpdir and
    # no database.
    def observe
      @unreadable_dirs = []
      out = []
      # A worklist rather than recursion, so "descend" is one explicit decision in one place.
      stack = [ [ @root, "" ] ]
      until stack.empty?
        dir, prefix = stack.pop
        each_child(dir, prefix) do |path, rel, stat, name|
          # Dispatched on lstat, which is load-bearing for symlink safety: a symlink is neither directory?
          # nor file?, so it is never indexed and a link to a directory is never descended. `stat` would
          # index bytes twice, or files outside the root. The symlink tests catch that regression.
          if stat.directory?
            out << Observation.new(rel_path: rel, size: nil, mtime: nanos(stat), dir: true)
            # Skip the contents, keep the marker: the `.git` directory itself is observed and indexed (it is
            # the evidence of a working tree), and only the descent is declined. Not a skip-list wedge: the
            # marker is observed, so it pairs normally. Library::RepoMetadata has the rule.
            stack << [ path, rel ] unless Library::RepoMetadata.marker?(name)
          elsif stat.file?
            out << Observation.new(rel_path: rel, size: stat.size, mtime: nanos(stat), dir: false)
          end
          # Anything else (symlink, FIFO, socket, device) is deliberately not indexed: no bytes to serve,
          # and a FIFO would block forever on open.
        end
      end
      out
    end

    private

    def each_child(dir, prefix)
      names =
        begin
          Dir.children(dir.to_s)
        rescue Errno::ENOENT
          return # vanished mid-scan; the next pass sees the truth
        rescue SystemCallError => e
          # Cannot list this directory (unmounted NAS, stale NFS handle, permissions). Record it: its
          # subtree is unobserved, not gone.
          @unreadable_dirs << (prefix.presence || ".")
          Rails.logger.warn("library scan: cannot list #{display(prefix)}: #{e.class} (#{e.message})")
          return
        end

      names.each do |name|
        # A NAS can hold filenames that are not valid UTF-8. Such a name raises ArgumentError (not a
        # SystemCallError) the moment anything touches it, and with no transaction one such file would
        # kill every pass at the same entry.
        #
        # Skip rather than scrub: a scrubbed name no longer resolves to the real bytes. Skipping here keeps
        # it out of vanished_paths, so it can never be tombstoned. macOS cannot create the fixture, so this
        # is pinned at the Reconciler level.
        unless name.valid_encoding?
          Rails.logger.warn("library scan: skipping #{name.scrub.inspect} — filename is not " \
                            "valid #{name.encoding}")
          next
        end

        rel = prefix.empty? ? name : "#{prefix}/#{name}"
        next if rel == TRASH_PREFIX
        next if name.start_with?(TEMP_PREFIX) # see TEMP_PREFIX: indexing it wedges the library
        # OS clutter, via the same Library::OsClutter predicate the write guards refuse on, so the skip and
        # the refusal cannot drift. Skipping here keeps it out of vanished_paths. No log: this is routine
        # noise on every scan.
        next if Library::OsClutter.ignore?(rel)

        path = dir.join(name)
        stat =
          begin
            # lstat, not stat: a symlink must be identified, not resolved (see #observe). One syscall gives
            # kind, size and mtime.
            path.lstat
          rescue Errno::ENOENT
            next # vanished mid-scan
          rescue SystemCallError => e
            Rails.logger.warn("library scan: skipping #{display(rel)}: #{e.class} (#{e.message})")
            next
          end

        # `name` travels with `rel` so the call site can ask a leaf question without rebuilding it.
        yield path, rel, stat, name
      end
    end

    def display(rel) = rel.presence&.inspect || "the library root"

    # mtime in unix nanoseconds, the unit of nodes.mtime: adapters must convert, never pass seconds
    # through. FileLayer::Share#stat passes node.mtime through untouched, so this is the only place the
    # unit is established for a share library.
    def nanos(stat) = stat.mtime.to_i * 1_000_000_000 + stat.mtime.nsec
  end
end
