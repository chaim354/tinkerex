class Node < ApplicationRecord
  include Node::Movable

  belongs_to :user

  KINDS = %w[file dir symlink].freeze

  validates :node_id, presence: true, uniqueness: { scope: :user_id }
  validates :name, presence: true
  validates :kind, inclusion: { in: KINDS }

  scope :present, -> { where(deleted: false) }

  # "STILL IN THE TRASH", NAMED ONCE (CLAUDE.md §14a, "the two tombstone kinds"; this names their
  # states and collapses nothing). `deleted`, `storage_path` and `trash_root_node_id` together say
  # whether a row is live, a SCAN tombstone (path kept, no entry), a member of a trash entry, or
  # the entry's root. It is the column AND the trash shape, never the column alone: code from
  # before the column revived a row without clearing it, so a LIVE folder can still name itself,
  # and a file sent to restore that folder first would be refused for good. The condition was
  # written out three times in two files, and the fix for the live self-named folder had to find
  # all three. On chunk_remote the column is always NULL, so both answer false or empty there.
  scope :trash_entry_roots, -> {
    where(deleted: true, storage_path: nil).where(arel_table[:trash_root_node_id].eq(arel_table[:node_id]))
  }

  # A trash tombstone: a member of an entry, or its root.
  def trash_tombstone? = deleted? && storage_path.nil? && trash_root_node_id.present?

  # THE `.git` MARKER IS INDEXED ON PURPOSE AND DISPLAYED NEVER. Library::RepoMetadata explains
  # why it is kept: it is the evidence that a directory IS a working tree, which is what
  # Project::Attacher's :in_working_tree reads to stop the intake sweep filing a repo's root
  # files away by category. None of that is a reason to render a tile for it.
  #
  # EXCLUDED BY NAME, which is exact and costs no extra query — and on share and s3 the name is
  # the whole of it, because the contents beneath the marker are never observed and so have no
  # rows at all.
  #
  # KNOWN LIMITATION ON chunk_remote, RECORDED RATHER THAN HALF-FIXED: there the `nodes` table
  # MIRRORS the sync server's tree and the desktop client syncs `.git` whether this app likes it
  # or not, so the files INSIDE `.git` do exist as rows. This hides the MARKER on every backend
  # and does NOT hide those descendants from the flat by-extension view. Closing that needs a
  # recursive CTE on a page already in the hot path — a real per-request cost, on the product's
  # main deployment, to tidy a view — and §14j says that tree is the sync server's to decide
  # about. If it becomes a real complaint the fix belongs there, or in a materialized ancestor
  # column, not in a CTE bolted onto FilesController#index.
  scope :outside_repo_metadata, -> { where.not(name: Library::RepoMetadata::DIR_NAME) }

  # DOT-PREFIXED ENTRIES ARE HIDDEN BY DEFAULT AND REACHABLE ON REQUEST — the Finder/`ls`
  # convention, and the answer to a library where `.gitignore` x17, `.github` x11, `.piopm` x11 and
  # `.clang-format` x6 sat between the user's models on the deployed share box (78 nodes).
  #
  # A DISPLAY FILTER, NOT A SKIP, AND THE DISTINCTION IS THE ONE §14b IS BUILT AROUND. Skipping
  # these at the OBSERVER would stop them being indexed at all — and the instant a name becomes
  # unobservable, any live node still pointing there is a ghost the Reconciler can never pair,
  # whose tombstone trips the mass-deletion guard and refuses that scan AND EVERY SCAN AFTER IT,
  # permanently. That blind spot has cost four separate wedges. Hiding a row that still exists,
  # still syncs and still attaches to projects costs nothing and is trivially reversible, which is
  # exactly why `.git` was already handled this way rather than at the scanner.
  #
  # `.git` IS EXCLUDED SEPARATELY AND STAYS HIDDEN EVEN WITH HIDDEN FILES SHOWN. It is not more
  # dot-prefixed clutter: Library::RepoMetadata keeps the marker indexed as the EVIDENCE that a
  # directory is a working tree (Project::Attacher reads it), and on share and s3 nothing
  # beneath it is observed at all — so revealing it offers an empty folder that cannot be opened
  # usefully. Folding it into this scope would also make "show hidden" quietly change what the
  # intake sweep's marker looks like to a reader debugging it. Two rules, two reasons.
  #
  # LIKE, NOT A RUBY FILTER, because #index counts with `.count` on this same scope before it
  # loads rows — filtering in Ruby would make the truncation banner and the pager count files the
  # page never renders, which is the §14b bug this scope's placement already exists to avoid.
  # `LIKE '.%'` is adapter-agnostic (SQLite and Postgres both), and a leading dot carries no
  # wildcard meaning, so no escaping is needed.
  #
  # STRAY `*.ptr` POINTER STUBS (stage 3, S3-1) ARE EXCLUDED UNCONDITIONALLY, NOT GATED ON
  # `show_hidden` THE WAY A DOT-FILE IS. A dot-file is ordinary clutter a user may reasonably want
  # to see (`.gitignore`, `.clang-format`); a `.ptr` stub is a leftover from the git-tracking arc
  # that NOTHING writes any more and no user has a reason to ever look at — `rake
  # projects:sweep_pointers` is the write side that actually removes one (through the port, into
  # the trash, never the two kinds this app already knows to keep distinct — see §14a's "two
  # tombstone kinds"); this is the read side, a display rule exactly like `.git`'s marker two
  # scopes up, and for the same reason: hiding a row that still exists and still syncs costs
  # nothing and is trivially reversible, where skipping it at the OBSERVER would be the §14b
  # blind spot a fifth time. `LIKE '%.ptr'` (a suffix, not the whole name) because the stub sits
  # beside its real file under that file's own name plus the suffix, not under a fixed basename.
  #
  # BUILD-OUTPUT DIRECTORIES JOIN THE DOT-DIRS (stage 4, S4-2; story 4.8), gated on `show_hidden`
  # exactly as they are — not unconditional like `.git` or `*.ptr`, because there IS a reason to
  # open one (a linker map, a generated header) and "Show hidden" is already the way in.
  # `Library::BuildOutput` holds the names and the whole argument, including why this is a DISPLAY
  # rule that must never reach an observer or a write guard, and why `build` is not on the list.
  scope :visible_entries, ->(show_hidden = false) {
    scope = outside_repo_metadata.where.not("name LIKE ?", "%.ptr")
    return scope if show_hidden

    # WRITTEN AS A POSITIVE `where("NOT (...)")` rather than `where.not(name: …, kind: "dir")`:
    # multi-attribute `where.not` builds a NAND, which is correct here and is exactly the kind of
    # correctness a later reader has to look up. `kind` is NOT NULL (db/schema.rb), so the
    # predicate has no third answer to leak rows through.
    scope.where.not("name LIKE ?", ".%")
         .where("NOT (kind = 'dir' AND name IN (?))", Library::BuildOutput::NAMES)
  }

  # `ESCAPE '\'` IS NOT DECORATION, AND WITHOUT IT sanitize_sql_like BELOW IS A NO-OP ON HALF THE
  # DEPLOYMENTS. Postgres treats backslash as LIKE's escape character by default; SQLite has NO
  # default escape character at all, so the backslash sanitize_sql_like inserts is matched as a
  # LITERAL backslash and `_` stays a wildcard. Verified on this repo's connection:
  #
  #   'x.st\l' LIKE '%.st\_'                -> 1   (self-host: escaping did nothing)
  #   'x.st\l' LIKE '%.st\_' ESCAPE '\'     -> 0
  #
  # FilesController::EXT_RE makes both unreachable from the type filter today -- it drops `%` and
  # `_` outright -- but "fails closed by accident on one database" is not defense in depth, and the
  # two would have disagreed the moment the whitelist was loosened. One clause, both databases,
  # same answer. LOWER(name), not a bare LIKE: SQLite's LIKE is ASCII-case-insensitive and
  # Postgres' is not, so the bare form would answer differently on self-host and managed.
  #
  # MOVED HERE FROM FilesController ON 2026-12-08, when the Laser, CNC and Design places became a
  # second reader (Files::PlacesController). The Library's type filter's WHERE and ORDER BY and a
  # place's listing all read this one clause and the one pattern below.
  LIKE_EXT = "LOWER(name) LIKE ? ESCAPE '\\'".freeze

  # The ONE place the match pattern is built. `ext` is expected downcased.
  def self.like_ext_pattern(ext) = "%.#{sanitize_sql_like(ext)}"

  # Every FILE whose name ends in one of `exts`. One OR-ed LIKE per extension, all bound -- the
  # interpolation is the CLAUSE (a fixed string repeated), never a value. No extensions is no rows,
  # never an empty WHERE that would match everything.
  #
  # `kind: "file"` EXCLUDES SYMLINKS AS WELL AS DIRECTORIES, AND THE SYMLINK HALF IS A DECISION,
  # not a spillover from the directory one. Spec §6.3 argues only the directory ("a directory has
  # no extension and never appears in a type view"); this is the missing sentence. A type filter
  # asks "show me my STLs", and a symlink named alias.stl is NOT an STL -- its content is a path to
  # one. That is the same answer the Library's Type column and sort_key give it (both say
  # "Symlink", not "STL"), so admitting it here would put a row in the results whose own Type cell
  # contradicts the filter that selected it.
  #
  # A DELIBERATE DIVERGENCE FROM THE FOLDER VIEW, WHICH DOES LIST THEM -- do not "fix" it back. The
  # two views answer different questions: a folder view shows what is IN a folder, so omitting a
  # symlink would hide something that is really there, while a type view shows what you asked for
  # and this is not that type. Where the link points inside the library the real file is already in
  # the results on its own row; where it points outside, there is no file of that type to list.
  # It is also why FilesController#flat_order needs no symlink branch to match sort_key's: its
  # CASE only ever ranks rows this scope admitted, and no symlink is one.
  scope :with_extension, ->(exts) {
    next none if exts.empty?

    where(kind: "file").where(Array.new(exts.size, LIKE_EXT).join(" OR "), *exts.map { |e| like_ext_pattern(e) })
  }

  def dir? = kind == "dir"
  def file? = kind == "file"
  def symlink? = kind == "symlink"

  def children
    user.nodes.present.where(parent_node_id: node_id)
  end

  # This node's bytes through the port (Node::Bytes.read): the current content, or the one
  # `version_id` names (a version UUID on chunk_remote, a content hash on share/s3).
  def read_bytes(version_id: nil) = Node::Bytes.read(user, node_id:, version_id:)

  # The same read by id, for a caller holding a node_id and no row (GeneratePreviewJob).
  def self.read_bytes(user, node_id:, version_id: nil) = Node::Bytes.read(user, node_id:, version_id:)
end
