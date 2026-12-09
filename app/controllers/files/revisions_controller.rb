module Files
  # ONE FILE'S BYTES AT ONE COMMIT, for the history panel's diff view, split out of FilesController's
  # `history_blob` action (2026-12-09); the route, helper and wire are unchanged.
  class RevisionsController < ApplicationController
    include FileLayerRescues
    include FileHistory

    # GET /files/:id/history/:oid — this file's bytes at that commit, as text, for the diff view. The
    # server ships two blobs and diffs neither, exactly as RepoHeadBlobsController#show does.
    #
    # 404 COVERS ALL THREE WAYS TO MISS -- an absent path at that commit, an oid this repository does
    # not contain, and an oid belonging to some other repository -- because every one of them is a
    # URL parameter naming something that is not there, and the caller cannot act on the difference.
    def show
      node, root = repo_context!
      walker, = open_history(root)
      rel = walker && repo_relative_path(node, root)
      content = rel && walker.blob_at(params[:oid], rel)
      return head :not_found if content.nil?

      render plain: content, content_type: "text/plain"
    end
  end
end
