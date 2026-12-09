module Library
  # One entry as an observer saw it: what Library::Scanner and Library::S3Observer produce and
  # Library::Reconciler consumes. `Library::Scanner::Observation` is an alias of this class.
  #
  # `size` is nil for directories: a directory's st_size is an allocation detail, not a file size.
  #
  # `content_hash` is optional. On a share identity costs a read of the bytes, so the Reconciler
  # hashes lazily and skips unchanged (path, mtime, size) files unopened. On S3 identity arrives
  # free in the listing, and hashing lazily would mean downloading the object. An observer that
  # already knows the identity passes it here; the Reconciler then uses it verbatim and never calls
  # its reader.
  #
  # The value is opaque on purpose: a share gives a bare SHA-256 hex digest, S3 a namespaced
  # `md5:`/`sha256:`/`etag:` string (FileLayer::S3::ObjectIdentity). The Reconciler only compares
  # two values for equality, always from the same backend. Do not normalize or parse it here.
  Observation = Data.define(:rel_path, :size, :mtime, :dir, :content_hash) do
    # The default for `content_hash`. Data routes both positional and keyword construction (and
    # `#with`) through #initialize, so this serves all of them; overriding `self.new` would not.
    # A four-argument Observation and one with `content_hash: nil` must be `==`, because the
    # pairing buckets key on Observation equality (pinned by a test).
    def initialize(rel_path:, size:, mtime:, dir:, content_hash: nil) = super
  end
end
