require "rugged"

module Git
  # What happened in this repository, and to this path — as much of it as we can afford to look at.
  #
  # The cap is correctness, not an optimisation, and must not be made optional: over a network
  # mount each commit costs a round trip per object. There must never be an "all history" call.
  #
  # `stopped` is load-bearing. Path filtering is sparse, so an empty result usually means "we
  # stopped looking", not "nothing happened". Only `:exhausted` licenses a caller to say there is
  # no history (docs/invariants/git-editing.md).
  #
  # Both questions come off one walk on purpose, so the two cannot drift on ordering, caps or what
  # stopping early means.
  class History
    Entry = Data.define(:oid, :message, :author_name, :author_email, :time) do
      def short_oid = oid[0, 8]
      def subject = message.to_s.lines.first.to_s.strip
    end

    Result = Data.define(:entries, :walked, :stopped) do
      # The one question the view may ask before saying "nothing here".
      def exhausted? = stopped == :exhausted
    end

    DEFAULT_LIMIT      = 25
    DEFAULT_WALK_LIMIT = 250
    MAX_WALK_LIMIT     = 2_000

    def initialize(local_repo)
      @local = local_repo
      @repo = local_repo.rugged
    end

    def for_repo(limit: DEFAULT_LIMIT, walk_limit: DEFAULT_WALK_LIMIT)
      walk(limit:, walk_limit:) { true }
    end

    # Compares the blob oid at each commit against its first parent's only, as `git log` does by
    # default. Comparing against every parent lists the same change twice.
    def for_path(rel, limit: DEFAULT_LIMIT, walk_limit: DEFAULT_WALK_LIMIT)
      walk(limit:, walk_limit:) do |commit|
        parent = commit.parents.first
        blob_oid(commit, rel) != (parent && blob_oid(parent, rel))
      end
    end

    # The content of `rel` at `oid`, or nil — absent path, absent commit, or an oid belonging to
    # some other repository. Nil rather than raising: every caller answers a URL parameter, and a
    # 404 is the honest answer to all three.
    #
    # The `is_a?(Rugged::Commit)` guard is not redundant with the rescue: a real blob or tree oid
    # looks up fine, and its missing `#tree` raises NoMethodError, which would reach the caller as
    # a 500.
    def blob_at(oid, rel)
      commit = @repo.lookup(oid)
      return nil unless commit.is_a?(Rugged::Commit)

      entry = commit.tree.path(rel)
      blob = @repo.lookup(entry[:oid])
      blob.is_a?(Rugged::Blob) ? blob.content : nil
    rescue Rugged::OdbError, Rugged::TreeError, Rugged::InvalidError, TypeError
      nil
    end

    private

    def walk(limit:, walk_limit:)
      return Result.new(entries: [], walked: 0, stopped: :exhausted) if @local.unborn?

      cap = [ walk_limit.to_i, MAX_WALK_LIMIT ].min
      entries = []
      walked = 0
      stopped = :exhausted

      walker = Rugged::Walker.new(@repo)
      # Explicit ordering: libgit2 does not specify the walker's default.
      walker.sorting(Rugged::SORT_DATE)
      walker.push(@repo.head.target)

      walker.each do |commit|
        if walked >= cap
          stopped = :walk_limit
          break
        end
        walked += 1
        next unless yield(commit)

        entries << entry_for(commit)
        if entries.size >= limit
          stopped = :limit
          break
        end
      end

      Result.new(entries:, walked:, stopped:)
    end

    def entry_for(commit)
      Entry.new(oid: commit.oid, message: commit.message,
                author_name: commit.author[:name], author_email: commit.author[:email],
                time: commit.author[:time])
    end

    def blob_oid(commit, rel)
      commit.tree.path(rel)[:oid]
    rescue Rugged::TreeError
      nil
    end
  end
end
