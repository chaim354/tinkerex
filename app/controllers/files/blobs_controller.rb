module Files
  # A FILE'S BYTES, split out of FilesController's `blob` action (2026-12-09). Both routes —
  # /files/:id/blob and /files/:id/blob/*filename — point here, unchanged.
  class BlobsController < ApplicationController
    include FileLayerRescues
    # ONE delivery switch, shared with the sessionless Public::FilesController (stage 3,
    # S3-4). It carries SAFE_INLINE_TYPES and the disposition policy; #show below supplies
    # the node and the user. See app/controllers/concerns/file_delivery.rb.
    include FileDelivery

    # --- Download / view bytes ---------------------------------------------------
    # GET /files/:id/blob — hand the browser the file's bytes, however THIS deployment holds them.
    #
    # THE DELIVERY SWITCH AND THE DISPOSITION POLICY ARE `FileDelivery`'s (stage 3, S3-4), shared
    # verbatim with the sessionless public file route. What is left HERE is the one thing that
    # cannot be shared: which node this request is allowed to see. A node id that doesn't belong to
    # current_user (or doesn't exist) → 404 via FileLayerRescues' rescue_from, never a
    # 500 and never another user's data.
    def show
      node = current_user.nodes.present.find_by!(node_id: params[:id])
      deliver_file(current_user, node, download: params[:download].present?)
    end
  end
end
