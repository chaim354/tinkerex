module Files
  # One file's bytes at one commit, as text, for the history panel's diff view. The server ships
  # blobs and diffs neither, as RepoHeadBlobsController#show does.
  class RevisionsController < ApplicationController
    include FileLayerRescues
    include FileHistory

    # GET /files/:id/history/:oid. 404 covers every way to miss (no such path at that commit, an
    # unknown oid, another repository's oid): the caller cannot act on the difference.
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
