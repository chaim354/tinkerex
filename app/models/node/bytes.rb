# Shim over the FileLayer port, kept because GeneratePreviewJob does
# `retry_on Node::Bytes::FetchError` and rescues these constants. Prefer FileLayer.current.read in
# new code.
class Node::Bytes
  NotFound   = FileLayer::NotFound
  FetchError = FileLayer::FetchError
  MAX_BYTES  = FileLayer::MAX_BYTES

  # `version_id` is the caller-facing name for the port's content_token: a version UUID on
  # chunk_remote, a content hash on share/s3.
  def self.read(user, node_id:, version_id: nil)
    FileLayer.current.read(user, node_id:, content_token: version_id)
  end
end
