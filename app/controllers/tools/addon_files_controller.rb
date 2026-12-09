module Tools
  # GET /tools/:key/file/:node_id: one library file's bytes, to the addon that asked (`host.files.read`).
  class AddonFilesController < BaseController
    include AddonDoor

    # The `library:read` gate is declaration consistency, not containment. A bundle is same-origin
    # code in the signed-in session and can call another addon's file route; what the gate buys is
    # that an addon reading the library must say so on the card the operator reads at publish time.
    #
    # The `current_user` scope is the real guard. The adapters also re-scope today, but the port's
    # contract is that the caller has already decided the request is legitimate, so the day an
    # adapter trusts it this line is the whole guard. An unknown id and another user's id must
    # answer identically, or the endpoint confirms a stranger's node exists.
    #
    # Always `application/octet-stream` + `attachment` + `nosniff`, whatever the file is: never
    # Marcel's answer and never FileDelivery's inline allowlist. The only caller is a `fetch` reading
    # `.arrayBuffer()`, which no header affects. A `.js` file served as text/javascript trips
    # `verify_same_origin_request` (fetch is not XHR) and answers 422; and skipping that guard, as
    # AddonAssetsController does, would let a third-party `<script src>` execute and read a user's
    # own file. The opaque type makes that structurally impossible without a list of
    # script-capable types to keep current. For the same reason there is no `host.files.blobUrl`:
    # forced to attachment, this URL cannot back an `<img src>`.
    #
    # The Delivery match has all three variants and no `else` (§14a): a new variant with no consumer
    # here must raise, not answer a blank 200 that an addon reads as an empty file.
    #
    # On s3, `Redirect` sends the browser to a presigned URL at the object store, so the bucket's
    # CORS policy must allow this app's origin (docs/addon-api-v1.md). Streaming through Rails
    # instead is what §15 forbids.
    OPAQUE_TYPE = "application/octet-stream".freeze

    def show
      unless @addon.declares_permission?("library:read")
        return render json: { error: "forbidden_capability",
                              message: "This addon's manifest does not declare library:read." },
                      status: :forbidden
      end

      node = current_user.nodes.present.find_by(node_id: params[:node_id], kind: "file")
      return render_file_not_found if node.nil?

      filename = node.name
      delivery = FileLayer.current.download(current_user, node_id: node.node_id,
                                            disposition: "attachment", content_type: OPAQUE_TYPE)

      case delivery
      in FileLayer::Delivery::Redirect(url:)
        redirect_to url, allow_other_host: true
      in FileLayer::Delivery::SendFile(path:)
        response.headers["X-Content-Type-Options"] = "nosniff"
        send_file path, disposition: "attachment", type: OPAQUE_TYPE, filename:
      in FileLayer::Delivery::Stream(enum:)
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["Content-Type"] = OPAQUE_TYPE
        response.headers["Content-Disposition"] =
          ActionDispatch::Http::ContentDisposition.format(disposition: "attachment", filename:)
        self.response_body = enum
      end
    rescue FileLayer::NotFound
      render_file_not_found
    end

    private

    # 404, rescued here rather than left to AddonDoor's class-level NotFound arm, which answers 422
    # "Your library refused that write." That is right for the save door and a lie on a read: a 422
    # sends an addon author looking at their own code for a file the user deleted.
    #
    # One answer for three causes (no such node, someone else's node, bytes gone), deliberately:
    # splitting them would report whether a stranger's node id exists.
    def render_file_not_found
      render json: { error: "not_found", message: "No such file in your library." },
             status: :not_found
    end
  end
end
