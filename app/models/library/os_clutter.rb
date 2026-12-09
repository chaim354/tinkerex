module Library
  # OS-generated clutter the library never indexes and never accepts as a write destination.
  #
  # One list for two jobs, and they must stay one:
  #   1. The observers (Library::Scanner, Library::S3Observer) skip these so they never become
  #      nodes.
  #   2. The write guards (FileLayer::Share#observable!, FileLayer::S3#observable!) refuse them as
  #      destinations for write/move/undelete.
  # A name the observers skip but the write path accepts creates a live node the Reconciler can
  # never pair, since pairing needs an observation. Its tombstone trips the mass-deletion guard and
  # refuses that scan and every scan after it (§14b, the skip-list blind spot).
  #
  # macOS only, on purpose. Adding a name (e.g. Windows' `Thumbs.db`) changes indexing and adds a
  # write refusal, so it is a decision to make explicitly.
  module OsClutter
    # Exact-match segment names. Naming a directory skips its whole subtree, because #ignore?
    # matches any segment.
    NAMES = Set.new(%w[
      .DS_Store
      __MACOSX
      .Spotlight-V100
      .Trashes
      .fseventsd
      .TemporaryItems
      .DocumentRevisions-V100
      .apdisk
    ]).freeze

    # AppleDouble resource forks (`._bracket.stl`), written by the Finder on SMB/NFS/FAT. Matched by
    # prefix because the suffix is the real file's name.
    APPLE_DOUBLE_PREFIX = "._".freeze

    # Checks every segment, not just the leaf, so a write guard catches `__MACOSX/foo.stl`.
    def self.ignore?(rel)
      rel.to_s.split("/").any? { |segment| clutter_segment?(segment) }
    end

    def self.clutter_segment?(segment)
      NAMES.include?(segment) || segment.start_with?(APPLE_DOUBLE_PREFIX)
    end
  end
end
