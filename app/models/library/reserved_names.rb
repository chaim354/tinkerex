module Library
  # May a web door mint a node with this leaf name? The door-side half of the reserved-name rule
  # (§14b), for the writes that have no adapter guard behind them.
  #
  # FileLayer::Share#observable! and FileLayer::S3#observable! answer this about a path in their own
  # store. chunk_remote has no such guard: its uploads are the presigned two-phase flow and the sync
  # server does not check names. So the fix is at the door, never a third copy of the guard. One
  # condition must not have two answers across backends (§14a).
  #
  # The union, not the intersection. S3#observable! deliberately omits Scanner::TEMP_PREFIX (it writes
  # no temp keys). A door cannot know which backend is deployed, so it refuses everything any adapter
  # would refuse; the intersection would be the same divergence with the sign flipped. The cost is
  # that nobody may name a file with this app's temp prefix.
  #
  # Composed from Scanner::TRASH_PREFIX, Scanner::TEMP_PREFIX and Library::OsClutter, never a second
  # copy of the strings: one predicate consulted from both sides is how they cannot drift.
  #
  # RepoMetadata.marker? joins for a different reason: `.git` is observed and kept when git made it,
  # but minting one through a door makes a folder that silently switches off the intake sweep beneath
  # it (Library::RepoMetadata).
  #
  # Not folded into Node::Move.valid_leaf_name?, the syntax check every door pairs with this.
  # Node::Move#call also validates names that already exist, and a macOS device legitimately syncs
  # `.DS_Store` nodes into a chunk_remote library; folding would make those permanently unmovable.
  #
  # This governs the web doors that mint a name, not a device push, which is the sync server's.
  module ReservedNames
    # `name` is a leaf: callers run Node::Move.valid_leaf_name? first. Non-strings answer false rather
    # than raising, so a nil name from a door's JSON reaches that door's routine refusal, not a 500.
    def self.reserved?(name)
      return false unless name.is_a?(String)

      # TRASH_PREFIX is exact, as the Scanner matches it (`.trashcan.svg` is an ordinary file).
      # TEMP_PREFIX is a prefix, as the Scanner matches it.
      name == Library::Scanner::TRASH_PREFIX ||
        name.start_with?(Library::Scanner::TEMP_PREFIX) ||
        Library::OsClutter.clutter_segment?(name) ||
        Library::RepoMetadata.marker?(name)
    end
  end
end
