module FileLayer
  # What `#begin_upload` hands back: the presigned two-phase flow's first answer.
  #
  # `node_id` is always present: minted when the caller supplied none (a browser upload creates a
  # new file), echoed back when it reused a node for a replace. Read it here rather than tracking
  # which case you are in.
  #
  # `put_urls` is keyed by chunk hash and covers exactly the entries in `missing`. A browser caller
  # PUTs to each URL; a server-side caller hands each missing hash to the port's `put_chunk`.
  UploadBegun = Data.define(:commit_id, :node_id, :put_urls, :missing)
end
