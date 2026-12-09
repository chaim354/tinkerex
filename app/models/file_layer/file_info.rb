module FileLayer
  # What the port knows about one live file, independent of backend.
  #
  # `content_token` identifies the file's current content state: a version UUID on chunk_remote
  # (restorable), a content hash on share/s3 (identifies the bytes, does not imply they are
  # recoverable). It is the value stored in the `version_id` columns of previews and file
  # attachments.
  #
  # `mtime` is unix nanoseconds, matching the bigint `nodes.mtime`. Adapters must convert: a
  # filesystem stat yields seconds, and passing that through is the nanos-overflow bug.
  FileInfo = Data.define(:node_id, :name, :kind, :size, :mtime, :content_token)
end
