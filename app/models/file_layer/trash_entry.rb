module FileLayer
  # One item in this deployment's trash: something the user deleted and can get back.
  #
  # Not a FileInfo on purpose. A FileInfo's `content_token` is meant to be handed back to `read`,
  # and the port refuses to read a tombstone on every backend, so reuse would mean a field holding a
  # value the port rejects. A trashed file also has `deleted_at`, which the trash view sorts by.
  #
  # `size` is nil for a directory, which has no size; the view renders an em-dash.
  TrashEntry = Data.define(:node_id, :name, :kind, :size, :deleted_at)
end
