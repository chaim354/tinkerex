# frozen_string_literal: true

# The one place the maker layer asks for a coalesced change batch, so Project::Intake can wrap its
# moves in one call without learning which backend answered (CLAUDE.md §14a).
#
# The split is whether there is a changelog to coalesce against. chunk_remote has one, on the sync
# server: left alone, an intake sweep pays one changelog pull per move, two WAN round trips per
# file, so FileLayer::ChunkRemote#batch defers the pull to the end of the batch. Share and s3 have
# no changelog, so the bare `yield` is the same behaviour with nothing to coalesce, not a degraded
# one.
module Library::Broadcast
  # The `is_a?` must not become a capability: the question is whether this adapter holds a
  # per-request batch to defer work into, a fact about ChunkRemote's implementation rather than
  # about the deployment. A future backend answering yes gets its own line beside this one.
  def self.batch(user, &block)
    return FileLayer.current.batch(user, &block) if FileLayer.current.is_a?(FileLayer::ChunkRemote)

    yield
  end
end
