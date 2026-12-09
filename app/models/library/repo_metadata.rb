module Library
  # Where a git repository keeps its own state, and the one place `.git` is spelled (§14b).
  #
  # The opposite of every other skip: Scanner::TRASH_PREFIX and Library::OsClutter skip the entry, so
  # no node exists. `.git` keeps the entry and skips what is under it:
  #
  #   .git            observed, indexed, one dir node; never minted   <- the marker
  #   .git/**         never observed, never writable                  <- the contents
  #
  # The marker is kept because it is the evidence that a directory is a working tree:
  # Project::Attacher's :in_working_tree reads it, and without it the intake sweep files a repo's root
  # files away by category. It exists on all three backends (chunk_remote mirrors whatever the desktop
  # client synced), so the question has one answer everywhere.
  #
  # Both halves are wired, as OsClutter requires: the observers skip the contents (Library::Scanner
  # declines the descent; Library::S3Observer drops the keys and synthesizes the marker), and the
  # write guards (FileLayer::Share#observable!, FileLayer::S3#observable!) refuse them, so a write can
  # never land a live node at a path no observation can pair.
  #
  # The write guards refuse at-or-beneath the marker, one segment stricter than the skip. Refusing the
  # marker itself creates no ghost; it stops minting one. A `.git` written through this app is never
  # a repo, only a folder that silently switches off the intake sweep beneath it. Real markers come
  # from git and are observed. Library::ReservedNames applies the same rule at the web doors.
  #
  # A directory, never a file: a submodule or linked worktree writes a `.git` file holding a `gitdir:`
  # pointer, and that is indexed as an ordinary file. Library::Scanner checks the kind with lstat;
  # Library::S3Observer, in a flat keyspace, asks #internal? so an object exactly at the marker path
  # falls through the same way.
  #
  # Git only. Adding `.svn`, `.hg` or others is an indexing change and a new write refusal, so it is
  # an explicit decision.
  module RepoMetadata
    DIR_NAME = ".git".freeze

    # Is this leaf name the marker directory itself? A leaf, never a path (use #marker_prefix).
    # Non-strings answer false rather than raising: a door's input is JSON, and a nil name must reach
    # that door's routine refusal, not a NoMethodError 500.
    def self.marker?(name)
      name.is_a?(String) && name == DIR_NAME
    end

    # The path up to and including the first `.git` segment, or nil. Library::S3Observer uses it to
    # synthesize the marker's dir observation; the write guards ask `.present?` on it (at or beneath).
    #
    # Whole segments, never a prefix match: `.gitignore` and `notes/git/` are ordinary.
    #
    # Outermost wins (`index`, not `rindex`): `a/.git/modules/b/.git` resolves to `a/.git`, so the
    # whole outer subtree is dropped.
    #
    # It coerces with `to_s` where #marker? refuses non-strings: this takes a path the app derived, and
    # its callers sit beside Library::OsClutter.ignore?, which also coerces. A Pathname must not answer
    # nil here while the sibling predicates still fire.
    def self.marker_prefix(rel)
      segments = rel.to_s.split("/")
      idx = segments.index(DIR_NAME)
      idx && segments[0..idx].join("/")
    end

    # Is `rel` strictly beneath a marker? The observers' question. The write guards' question is
    # `marker_prefix(rel).present?` (at or beneath). They differ on exactly one path, the marker
    # itself, which is indexed but not writable. Derived from marker_prefix so the two cannot disagree
    # about which paths have a marker.
    #
    # The `!= rel` term is not a no-op: in a flat keyspace an object can sit exactly at the marker path
    # (a `gitdir:` pointer file). Answering true for it would make s3 drop it while Library::Scanner
    # indexes it, one condition with two answers across backends (§14a).
    def self.internal?(rel)
      prefix = marker_prefix(rel)
      !prefix.nil? && prefix != rel
    end
  end
end
