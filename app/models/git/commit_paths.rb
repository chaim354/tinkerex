require "rugged"

module Git
  # HEAD's tree with the selected paths replaced. The class is named for the rule
  # (docs/invariants/git-editing.md).
  #
  # Never `index.clear` followed by add_all: that commits whatever is lying around the working
  # tree, and passes every bytes-oriented test because the selected files' bytes are right.
  #
  # Never leave the index untouched either: it would still hold the old blob for a committed path,
  # and the maker's `git status` would report it staged-and-different. Read the index, update the
  # committed entries, write it back.
  #
  # "Replaced" includes "replaced with nothing": a selected path the maker deleted has its entry
  # removed. The danger a deletion adds is to the paths not selected (see #remove).
  #
  # The write window is two operations wide. Objects are content-addressed and safe to write
  # early, so blobs and trees go first; only the ref update and the index write need a lock, and
  # on a network filesystem the lock is the risky part.
  #
  # Each selected path is read once, before either (#read_entry), and both the tree and the index
  # are written from that read. A write landing mid-commit can leave the working tree newer than
  # the commit, but can never make the index disagree with the commit about a path it recorded.
  class CommitPaths
    class RefMoved < StandardError; end
    class NothingToCommit < StandardError; end

    def initialize(local_repo)
      @local = local_repo
      @repo = local_repo.rugged
    end

    # `expected_head` is the compare-and-swap. A caller that read the head, rendered a page and
    # came back passes what it saw; a mismatch means another commit landed meanwhile and this
    # one must be re-shown rather than silently layered on top.
    def call(paths:, message:, expected_head: nil)
      raise NothingToCommit if paths.empty?

      parents = @local.unborn? ? [] : [ @repo.head.target ]
      if expected_head && (parents.first&.oid != expected_head)
        raise RefMoved, "another commit landed while you were reviewing"
      end

      entries = paths.uniq.index_with { |rel| read_entry(rel) }
      builder = tree_builder(parents.first)
      entries.each { |rel, entry| stage(builder, rel.split("/"), entry) }

      oid = Rugged::Commit.create(@repo,
                                  tree: builder.write, message: message.to_s,
                                  parents: parents.map(&:oid),
                                  update_ref: ref_name,
                                  author: identity, committer: identity)
      refresh_index(entries)
      oid
    end

    private

    # HEAD's tree is the starting point, which is the whole design: without a source tree the commit
    # would contain only the selected paths and delete the rest of the repository.
    def tree_builder(head_commit)
      head_commit ? Rugged::Tree::Builder.new(@repo, head_commit.tree) : Rugged::Tree::Builder.new(@repo)
    end

    # The one place a selected path is read: nil when the file is gone from the working tree, else
    # its blob and mode. Everything after writes from this answer; a second read anywhere is a
    # second answer, and a write between the two would make the commit and the index disagree.
    def read_entry(rel)
      return nil unless File.exist?(File.join(@local.workdir, rel))

      { oid: Rugged::Blob.from_workdir(@repo, rel), mode: filemode_for(rel) }
    end

    # Nested paths need each intermediate tree rebuilt, so this recurses.
    #
    # It reads nothing: it carries only the position in the tree and the entry #read_entry
    # decided. A read here would be the second read the class header forbids.
    def stage(builder, segments, entry)
      # A selected path gone from the working tree is a deletion, not an error. Only the selected
      # path: sweeping up every absent path is index.clear's mistake one level down.
      # #remove owns the whole descent from here, so the recursion below never holds a nil entry.
      return remove(builder, segments) if entry.nil?

      if segments.size == 1
        builder.insert(name: segments.first, oid: entry[:oid], filemode: entry[:mode])
        return
      end

      head = segments.first
      sub_oid = builder[head]&.fetch(:oid, nil)
      sub = sub_oid ? Rugged::Tree::Builder.new(@repo, @repo.lookup(sub_oid)) : Rugged::Tree::Builder.new(@repo)
      stage(sub, segments.drop(1), entry)
      builder.insert(name: head, oid: sub.write, filemode: 0o040000)
    end

    # #stage's mirror: the entry goes away and every parent tree is rebuilt on the way back up.
    # Like #stage it reads nothing.
    #
    # A path in neither the working tree nor HEAD (LocalRepo's `:missing`) is a no-op, not an
    # error: `Tree::Builder#remove` answers false for a name it does not hold, and a missing
    # intermediate tree returns before anything is built, so no empty directory is invented.
    #
    # A directory that loses its last entry is pruned, never written back empty: git has no empty
    # directories. Emptiness is read off the written tree, because the builder has no #size.
    def remove(builder, segments)
      return builder.remove(segments.first) if segments.size == 1

      head = segments.first
      sub_oid = builder[head]&.fetch(:oid, nil)
      return false unless sub_oid

      sub = Rugged::Tree::Builder.new(@repo, @repo.lookup(sub_oid))
      remove(sub, segments.drop(1))
      written = @repo.lookup(sub.write)
      return builder.remove(head) if written.count.zero?

      builder.insert(name: head, oid: written.oid, filemode: 0o040000)
    end

    # Preserve the executable bit a file already has. Dropping it silently un-chmods scripts.
    def filemode_for(rel)
      File.executable?(File.join(@local.workdir, rel)) ? 0o100755 : 0o100644
    end

    def ref_name
      return "HEAD" if @local.unborn?

      @repo.head.name
    end

    # Only the committed paths; anything wider is index.clear with extra steps.
    #
    # From the entries the tree was built from, never a second read: this runs after the ref has
    # moved, and a fresh read could stage something the commit does not carry.
    #
    # A deleted path takes `index.remove`, never `index.add`, or `git status` reports the deletion
    # just committed as still pending.
    #
    # `index[rel]` is asked first because `Rugged::Index#remove` raises on a path the index does not
    # hold, which would raise after the commit landed and the ref moved.
    def refresh_index(entries)
      index = @repo.index
      entries.each do |rel, entry|
        if entry
          index.add(path: rel, oid: entry[:oid], mode: entry[:mode])
        elsif index[rel]
          index.remove(rel)
        end
      end
      index.write
    end

    # Repo-local config if both halves are set, else the tinkerex account. Global git config is the
    # container's, not the maker's, so it is never a fallback. `users` has no name column, so the
    # address's local-part is the name; use the column if one is ever added.
    def identity
      cfg   = local_config
      name  = cfg["user.name"]
      email = cfg["user.email"]
      if name.present? && email.present?
        { name:, email:, time: now }
      else
        account = @local.user_email
        { name: account.split("@").first, email: account, time: now }
      end
    end

    # `.to_time`: Rugged refuses an ActiveSupport::TimeWithZone (TypeError, after the blobs and tree
    # are written). Time.current rather than Time.now keeps the app's zone for the offset.
    def now = Time.current.to_time

    # `.git/config` directly, never `@repo.config`, which is the whole stack (system, global, local)
    # and would answer with the container's identity, so the account fallback could never run. A
    # repository whose `.git` is a file (submodule, linked worktree) has no config here; every key
    # reads nil, so it takes the account fallback, which is correct.
    def local_config
      @local_config ||= Rugged::Config.new(File.join(@local.workdir, ".git", "config"))
    end
  end
end
