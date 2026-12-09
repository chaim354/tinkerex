module FileLayer
  # What `#finalize_upload` hands back: the presigned two-phase flow's second answer.
  #
  # `version_id` and `seq` are always present (a finalize that fails raises ChunksMissing and
  # returns nothing). They sit outside `info` because the upload response reads `version_id` even
  # when `info` is nil.
  #
  # `info` can be nil, and callers must guard for it: it describes the live node whose current
  # version is this one, and there may be none (under a conflict this commit's base was no longer
  # current). When present it is the node's current state, built the way `#stat` builds one.
  UploadFinalized = Data.define(:version_id, :seq, :info)
end
