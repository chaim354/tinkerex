module FileLayer
  # What this deployment's backend can do. The UI reads it to hide controls that would fail rather
  # than offer them. Each capability answers one question and must not be derived from another,
  # even where two agree on every backend today: agreement across three samples is not identity,
  # and a backend that splits them would silently get the wrong answer.
  #
  # versioned: does the backend keep old versions? chunk_remote yes; share and s3 are
  # current-state only (§14a).
  #
  # syncable: do devices maintain this tree through a changelog? chunk_remote only.
  #
  # presignable: can a download be handed to the client as a URL this app signed? s3 only.
  # chunk_remote is false because this app cannot verify that a URL another server signed points
  # off-box, so it streams. s3 is the one backend presignable and not versioned, which is why the
  # two must never collapse into one.
  #
  # scannable: does the catalog come from polling the store? share and s3 yes, because the user
  # also writes there (Finder, rclone, the S3 console). Not `!syncable?`: a push-notified backend
  # would answer false to both, and deriving one from the other would poll it forever.
  #
  # port_writable: which upload flow does the UI drive? true posts the bytes to the port's `write`
  # (share, s3); false drives the port's presigned `begin_upload`/`finalize_upload` (chunk_remote).
  # It is not "can this deployment accept uploads": chunk_remote accepts them all day, and that
  # reading hides the upload button on the main deployment. Not `!syncable?` and not `scannable`:
  # scannable asks where the catalog comes from, this asks which door bytes go in.
  #
  # local_worktree: is the library a real filesystem this process can hand to git in place? share
  # true; s3 false (a flat keyspace has no directory); chunk_remote false (the bytes are remote).
  # Not `scannable` and not `port_writable`, both of which are true for s3.
  #
  # Never spell any of these as `is_a?(FileLayer::Share)`: a class check once made Library::ScanJob
  # answer false for S3 and silently never index the library (§14b). A new backend gets a new
  # answer here, never a rewrite of the callers.
  Capabilities = Data.define(:versioned, :syncable, :presignable, :scannable, :port_writable,
                             :local_worktree) do
    def versioned? = versioned
    def syncable? = syncable
    def presignable? = presignable
    def scannable? = scannable
    def port_writable? = port_writable
    def local_worktree? = local_worktree
  end
end
