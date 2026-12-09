module Library
  # Directories whose contents are build output: hidden from every listing, and nothing else.
  #
  # A display rule, never a scan skip. Do not wire this into Library::Scanner, Library::S3Observer,
  # either adapter's `observable!` or Library::ReservedNames; that is Library::OsClutter's job, for
  # names no maker put there on purpose. These are the maker's own directories, and making a name
  # unobservable turns any live node there into a ghost the Reconciler can never pair, whose
  # tombstone trips the mass-deletion guard on every scan from then on (§14b, the skip-list blind
  # spot).
  #
  # Hides the entry, not its subtree: `Node.visible_entries` filters rows by name, so the flat
  # by-extension view still lists files beneath. Every listing that walks parents (folder view,
  # project Files panel, chooser, search) is covered.
  #
  # Gated on `show_hidden`, like a dot-dir: there are real reasons to open a build directory.
  #
  # Exact, lowercase names, the same exact match `Library::RepoMetadata.marker?` makes.
  #
  # `build` is deliberately absent: it is also a folder a maker plausibly makes themselves, and the
  # project page has no "Show hidden" control to get it back. Adding a name changes what every
  # listing shows, so it is a decision, not a net to widen. node_test.rb pins `build`'s absence.
  module BuildOutput
    NAMES = %w[node_modules __pycache__].freeze

    # For a caller that already holds a directory; `Node.visible_entries` asks the same question in
    # SQL, off the same constant.
    def self.dir?(name) = NAMES.include?(name.to_s)
  end
end
