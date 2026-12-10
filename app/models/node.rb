class Node < ApplicationRecord
  include Node::Movable

  belongs_to :user

  KINDS = %w[file dir symlink].freeze

  validates :node_id, presence: true, uniqueness: { scope: :user_id }
  validates :name, presence: true
  # Not an enum: `file!`/`dir!` would change a node's kind in place, as Library::Reconciler never does.
  validates :kind, inclusion: { in: KINDS }

  scope :present, -> { where(deleted: false) }

  # Trash entry roots (CLAUDE.md §14a, the two tombstone kinds). `deleted`, `storage_path` and
  # `trash_root_node_id` together say whether a row is live, a scan tombstone (path kept, no
  # entry), a member of a trash entry, or the entry's root. Always the column and the trash shape,
  # never the column alone: a live folder can still name itself, and reading the column alone would
  # refuse restores into it for good. On chunk_remote the column is always NULL. Callers use this
  # scope and never spell the condition out again.
  scope :trash_entry_roots, -> {
    where(deleted: true, storage_path: nil).where(arel_table[:trash_root_node_id].eq(arel_table[:node_id]))
  }

  # A trash tombstone: a member of an entry, or its root.
  def trash_tombstone? = deleted? && storage_path.nil? && trash_root_node_id.present?

  # The `.git` marker is indexed on purpose and never displayed: it is the evidence a directory is
  # a working tree (Library::RepoMetadata), but no reason to render a tile. Excluded by name; on
  # share and s3 nothing beneath it has rows.
  #
  # Known limitation on chunk_remote: the mirror includes files inside `.git`, and this does not
  # hide them from the flat by-extension view. Closing that needs a recursive CTE on a hot page; the
  # fix belongs on the sync server or in a materialized ancestor column, not in Library::Listing::Flat.
  scope :outside_repo_metadata, -> { where.not(name: Library::RepoMetadata::DIR_NAME) }

  # Dot-prefixed entries are hidden by default and shown on request. A display filter, never a
  # skip at the observer: an unobservable name leaves a live node the Reconciler can never pair,
  # which trips the mass-deletion guard on every scan after (CLAUDE.md §14b).
  #
  # `.git` is excluded separately and stays hidden even with hidden files shown: it is kept as the
  # evidence a directory is a working tree, and on share and s3 nothing beneath it is observed.
  #
  # LIKE, not a Ruby filter, because Library::Listing counts on this same scope; a Ruby filter would
  # make the truncation banner and the pager count rows the page never renders. A leading dot needs
  # no escaping.
  #
  # Stray `*.ptr` pointer stubs are excluded unconditionally: nothing writes them, no user needs to
  # see one, and `rake projects:sweep_pointers` removes them. Build-output directories
  # (Library::BuildOutput) are gated on `show_hidden` like dot-files, because there is a reason to
  # open one; that file holds why they must never reach an observer or a write guard.
  scope :visible_entries, ->(show_hidden = false) {
    scope = outside_repo_metadata.where.not("name LIKE ?", "%.ptr")
    return scope if show_hidden

    # A positive `where("NOT (...)")` rather than multi-attribute `where.not`, which builds a NAND
    # a reader would have to look up. `kind` is NOT NULL, so there is no third answer.
    scope.where.not("name LIKE ?", ".%")
         .where("NOT (kind = 'dir' AND name IN (?))", Library::BuildOutput::NAMES)
  }

  # `ESCAPE` is required: SQLite has no default LIKE escape character, so without it
  # sanitize_sql_like does nothing there and `_` stays a wildcard. LOWER(name) because SQLite's
  # LIKE is case-insensitive and Postgres' is not. One clause, both databases, same answer. The
  # Library's type filter and Files::PlacesController both read this clause.
  LIKE_EXT = "LOWER(name) LIKE ? ESCAPE '\\'".freeze

  # The ONE place the match pattern is built. `ext` is expected downcased.
  def self.like_ext_pattern(ext) = "%.#{sanitize_sql_like(ext)}"

  # Every file whose name ends in one of `exts`. The interpolation is the clause (a fixed string
  # repeated), never a value. No extensions is no rows, never an empty WHERE that matches everything.
  #
  # `kind: "file"` excludes symlinks on purpose: a symlink named alias.stl is not an STL, and the
  # Type column already calls it "Symlink". This diverges from the folder view, which does list
  # them; do not "fix" it back. A folder view shows what is in a folder; a type view shows what
  # you asked for. Library::Listing::Flat#order_by relies on no symlink reaching it.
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
