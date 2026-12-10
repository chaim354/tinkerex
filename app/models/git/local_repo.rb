require "rugged"

module Git
  # A git repository the maker brought, opened in place. There is a local filesystem
  # (`local_worktree`), or there is no commit button. No file under app/models/git/ reuses a name
  # an earlier, reverted design used (docs/invariants/git-editing.md).
  #
  # Nothing here writes. Opening, inspecting and refusing live here; the write is Git::CommitPaths,
  # so every refusal is decided before any object exists.
  #
  # The path comes from the port, never from a rebuilt string: FileLayer::Share#absolute_path
  # resolves inside the library root and raises on a NULL storage_path (§14b).
  class LocalRepo
    # Operations that leave a marker in .git and mean "a human is halfway through something".
    # Half-finished operations belong to real git, not a web form.
    IN_PROGRESS_MARKERS = {
      "MERGE_HEAD"        => "a merge",
      "REBASE_HEAD"       => "a rebase",
      "CHERRY_PICK_HEAD"  => "a cherry-pick",
      "REVERT_HEAD"       => "a revert",
      "BISECT_LOG"        => "a bisect"
    }.freeze

    # A lock is refused, never deleted (git-editing.md). `index.lock` is the common one; a ref lock
    # is the one that bites during a concurrent commit.
    LOCK_FILES = %w[index.lock HEAD.lock].freeze

    def self.open(root_node, adapter: FileLayer.current)
      new(root_node, adapter:)
    end

    attr_reader :root_node

    # Built from the repository's root node; the account a commit falls back to is its owner.
    def initialize(root_node, adapter: FileLayer.current)
      @root_node = root_node
      @user = root_node.user
      @adapter = adapter
    end

    def workdir = @workdir ||= @adapter.absolute_path(@root_node).to_s

    def rugged = @rugged ||= Rugged::Repository.new(workdir)

    # nil when this repository can be committed to; otherwise a sentence the UI shows verbatim.
    # One method, so `committable?` and the message can never disagree about why.
    def refusal
      return @refusal if defined?(@refusal)

      @refusal = compute_refusal
    end

    def committable? = refusal.nil?

    # True when HEAD points at a branch that has no commits yet. Allowed: the commit simply has
    # no parents.
    def unborn? = rugged.head_unborn?

    # git's own binary test: a NUL byte within the first 8 kB of the file (see #binary?).
    BINARY_SNIFF_BYTES = 8_000

    # What the commit box shows for one path. `state` is :modified, :added, :deleted, :unchanged,
    # :ignored or :missing; only the first three can be committed. `binary` is true when the
    # content cannot be handed to a diff view, and is false for a path with no bytes on disk.
    #
    # Everything the box knows about a path is on this row, computed once per request; a second
    # structure keyed by path would be a second thing that has to agree with it.
    Row = Data.define(:path, :state, :additions, :deletions, :binary) do
      def committable? = state == :modified || state == :added || state == :deleted
    end

    FullStatus = Data.define(:rows, :truncated_count)

    DEFAULT_STATUS_LIMIT = 500

    # Content against HEAD's blob, never a stat comparison: on a NAS over SMB/NFS, attribute caching
    # can make a stat-based "unchanged" answer wrong. git's stat cache assumes a local disk.
    def status_for(paths)
      paths.index_with { |rel| row_for(rel) }
    end

    # Everything git sees as changed, capped. The counterpart to #status_for, which answers about
    # paths a caller names; this one enumerates.
    #
    # Capped, like the history walk: every row costs a content comparison against HEAD's blob,
    # which is a round trip per object over a network mount. Sorted before the cap, and
    # `truncated_count` reaches the view, because a truncated list that does not say so is a lie.
    #
    # `.gitignore`d paths are dropped here, not in the view: git will not commit them without `-f`.
    #
    # `Rugged::Repository#status` takes a block (see #other_dirty_count). An ignored path arrives as
    # exactly `[:ignored]`, never beside another flag, so one `include?` is the whole filter.
    def full_status(limit: DEFAULT_STATUS_LIMIT)
      return FullStatus.new(rows: [], truncated_count: 0) unless committable?

      paths = []
      rugged.status { |path, flags| paths << path unless flags.include?(:ignored) }
      paths.sort!

      rows = paths.first(limit).map { |rel| row_for(rel) }.reject { |r| r.state == :unchanged }
      FullStatus.new(rows:, truncated_count: [ paths.size - limit, 0 ].max)
    end

    # How many other paths git sees as dirty. Counted, never listed: listing them is the staging
    # panel, and hiding them entirely would let the box misrepresent the repository.
    #
    # `Rugged::Repository#status` takes a block and returns no enumerator (it raises without one),
    # so `rugged.status.count { … }` cannot work. Accumulate inside the block.
    def other_dirty_count(known_paths)
      known = known_paths.to_set
      return 0 if unborn?

      count = 0
      rugged.status do |rel, flags|
        next if known.include?(rel)

        count += 1 if flags.any? { |f| f != :ignored }
      end
      count
    end

    # HEAD's bytes for one path, or nil when HEAD does not carry it (an untracked file). Public
    # because the browser diffs against it; the server ships both blobs and diffs neither.
    def head_blob_for(rel)
      entry = rugged.head.target.tree.path(rel)
      rugged.lookup(entry[:oid]).content
    rescue Rugged::TreeError
      nil # not in HEAD: an untracked file, which is :added
    end

    # The same, as text and never nil, for the endpoint that serves it. An unborn HEAD has no
    # blob for anything, so every path diffs against the empty document.
    def head_text_for(rel)
      return "" if unborn?

      head_blob_for(rel).to_s
    end

    # The account's address, for the commit-identity fallback. Exposed rather than reaching for
    # `@user.email` from CommitPaths so that class needs no User at all.
    def user_email = @user.email

    # HEAD's facts for a repository card. `short_oid` is 8 hex characters, not git's 7, to match
    # Git::History::Entry beside it.
    Head = Data.define(:oid, :short_oid, :summary, :author, :time)

    # nil when HEAD is unborn. The caller must ask `refusal`/`committable?` first, as for
    # `Git::History.new` (git-editing.md): reaching rugged dereferences the port's `workdir`.
    def head_summary
      return nil if unborn?

      c = rugged.head.target
      Head.new(oid: c.oid, short_oid: c.oid[0, 8], summary: c.message.lines.first.to_s.strip,
              author: c.author[:name], time: c.time)
    end

    # Tag names whose target is HEAD (a lightweight tag's own target, or an annotated tag's peeled
    # target), sorted; [] when none or when HEAD is unborn.
    def tags_at_head
      return [] if unborn?

      head = rugged.head.target_id
      rugged.tags.select { |t| t.target_id == head || (t.annotated? && t.annotation.target_id == head) }
           .map(&:name).sort
    end

    Tag = Data.define(:name, :oid)
    TAG_CAP = 200

    # Every tag with the commit it resolves to, name-sorted, for the release picker. Peeled, because
    # an annotated tag's own `target_id` is the tag object's oid, which matches no commit.
    #
    # Capped like every walk in this class, and sorted before the cap (git-editing.md): an unsorted
    # cap keeps an arbitrary subset, so two renders could offer different tags.
    #
    # For the picker only. Verifying a chosen tag goes through `tag(name)`, uncapped, so a real tag
    # past the cap is never refused as "no such tag".
    def tags
      return [] if unborn?

      rugged.tags.sort_by(&:name).first(TAG_CAP).map { |t| peel(t) }
    end

    # One tag by exact name, or nil. A direct ref lookup, so it sees every tag past any cap.
    def tag(name)
      return nil if unborn? || name.blank?

      found = rugged.tags[name]
      found && peel(found)
    end

    private

    # An annotated tag's target is the annotation object, with the commit one hop behind it; a
    # lightweight tag points at the commit itself.
    def peel(tag)
      Tag.new(name: tag.name, oid: tag.annotated? ? tag.annotation.target_id : tag.target_id)
    end

    def compute_refusal
      unless @adapter.capabilities.local_worktree?
        return "Committing needs a library on a local filesystem."
      end

      if (lock = LOCK_FILES.find { |f| File.exist?(File.join(workdir, ".git", f)) })
        return "Another git process may be using this repository (.git/#{lock} exists). " \
               "Close it, or remove that file yourself if you are sure nothing is running."
      end

      if (marker = IN_PROGRESS_MARKERS.keys.find { |f| File.exist?(File.join(workdir, ".git", f)) })
        return "This repository has #{IN_PROGRESS_MARKERS[marker]} in progress. Finish it in git first."
      end

      return "HEAD is detached, so a commit here would not be on any branch." if !unborn? && rugged.head_detached?

      nil
    rescue Rugged::RepositoryError, Rugged::OSError => e
      "This folder could not be opened as a git repository (#{e.class})."
    rescue FileLayer::FetchError
      raise # an unmounted share is 503, not a refusal sentence (§14a)
    end

    def row_for(rel)
      abs = File.join(workdir, rel)

      # Two situations, and conflating them is silent either way. In HEAD and gone from the
      # worktree is a real deletion the maker may commit; in neither is a stale repo_edits row the
      # commit box drops. One state for both would either make every stale row a committable
      # deletion or hide every real one.
      unless File.file?(abs)
        in_head = !unborn? && !head_blob_for(rel).nil?
        return Row.new(path: rel, state: in_head ? :deleted : :missing, additions: 0, deletions: 0, binary: false)
      end

      # The one row not read in full, so it sniffs its own 8 kB: the box mounts a diff for an
      # ignored path that has a catalog node. An unreadable file is listed as not binary rather
      # than failing the whole box.
      if rugged.path_ignored?(rel)
        return Row.new(path: rel, state: :ignored, additions: 0, deletions: 0, binary: binary?(sniff(abs)))
      end

      head_blob = unborn? ? nil : head_blob_for(rel)
      current   = File.binread(abs)
      binary    = binary?(current) # decided from the bytes already in hand, never a second open
      return Row.new(path: rel, state: :added, additions: current.lines.size, deletions: 0, binary:) if head_blob.nil?
      return Row.new(path: rel, state: :unchanged, additions: 0, deletions: 0, binary:) if head_blob == current

      added, removed = line_delta(head_blob, current)
      Row.new(path: rel, state: :modified, additions: added, deletions: removed, binary:)
    end

    # Which bytes cannot be diffed, by content: git's own rule, a NUL in the first 8 kB.
    #
    # Deliberately not `FileAttachment.text?`, which answers a name question off an extension
    # allowlist and says false for `.svg`, a common design file. Whether CodeMirror can take these
    # bytes is a content question (the content-versus-name distinction in
    # docs/invariants/files-preview.md), and answering it as git does keeps the panel and the
    # terminal agreeing.
    def binary?(bytes) = bytes.byteslice(0, BINARY_SNIFF_BYTES).include?("\x00".b)

    # `File.binread` with a length answers nil for an empty file, hence `.to_s`.
    def sniff(abs)
      File.binread(abs, BINARY_SNIFF_BYTES).to_s
    rescue SystemCallError
      ""
    end

    # A count, not a diff, but it must be the count git would report. Do not approximate with array
    # set operations: `Array#&` collapses repeated lines (blank lines, `end`) and inflates both
    # numbers. libgit2's own diff is already here and exact; `stat` is [additions, deletions].
    def line_delta(before, after)
      Rugged::Patch.from_strings(before, after).stat
    end
  end
end
