module Files
  # A file's bytes, at /files/:id/blob and /files/:id/blob/*filename.
  class BlobsController < ApplicationController
    include FileLayerRescues
    # The delivery switch and disposition policy, shared with the sessionless
    # public file route, Public::FilesController, verbatim.
    include FileDelivery

    # GET /files/:id/blob. The only thing decided here is which node this request may see: a node
    # that is not current_user's, or does not exist, is a 404 via FileLayerRescues, never another
    # user's data.
    def show
      node = current_user.nodes.present.find_by!(node_id: params[:id])
      deliver_file(current_user, node, download: params[:download].present?)
    end
  end
end
