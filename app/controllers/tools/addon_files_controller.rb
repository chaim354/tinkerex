module Tools
  # GET /tools/:key/file/:node_id — one library file's bytes, to the addon that asked (`host.files.read`).
  class AddonFilesController < BaseController
    include AddonDoor

    # GET /tools/:key/file/:node_id — ONE library file's bytes, to the addon that asked for it.
    #
    # THE GATE IS THE MANIFEST DECLARING `library:read`, AND IT IS DECLARATION CONSISTENCY RATHER
    # THAN CONTAINMENT — spec §8.1's own words, repeated here because a 403 in a controller reads
    # like a boundary and this one is not. A Ring 1 bundle is same-origin browser code in the
    # signed-in session: it can call `/tools/<some-other-key>/file/<id>` directly, and if that
    # addon's manifest declares the permission, it is served. What the gate buys is that an addon
    # which starts reading the library must SAY SO on the card the operator reads at publish time,
    # in a deployment where publishing a bundle IS the deploy.
    #
    # THE `current_user` SCOPE BELOW IS THE PART THAT IS REAL. Stated precisely, because the loose
    # version ("the only thing between one user's files and another's") is not quite true and a
    # test written against it passes under mutation: all three shipped adapters ALSO re-scope
    # inside their own `live_node!`, so removing this line today still answers 404 — via the port's
    # NotFound rather than this lookup. That is defence in depth, not a reason to delegate. The
    # port's contract is that the CALLER has already decided the request is legitimate
    # (Files::BlobsController#show scopes identically before calling), so an adapter is entitled to trust
    # it, and the day one does this line is the whole guard. Pinned with a port double that does
    # trust it, since a real adapter cannot tell the two implementations apart.
    #
    # It is also why an unknown id and another user's id answer identically: `find_by` over
    # `current_user.nodes.present` cannot tell them apart and must not — a 403-vs-404 split here
    # would confirm the existence of a stranger's node.
    #
    # ALWAYS `application/octet-stream` + `attachment`, WHATEVER THE FILE IS — never Marcel's
    # answer, and never the SAFE_INLINE_TYPES allowlist `FileDelivery` weighs for a human's browser
    # tab (that allowlist moved out of FilesController in stage 3, S3-4, when the public file route
    # became its second caller; `FilesController::SAFE_INLINE_TYPES` is still an alias of it).
    # Nothing is lost: the only caller is `host.files.read`, a `fetch` reading `.arrayBuffer()`,
    # and neither header affects a fetch body (the same reasoning that keeps image/svg+xml off the
    # service proxy's inline allowlist, §14c). Two things are gained, and the FIRST WAS A LIVE BUG
    # FOUND BY PROBING THIS ENDPOINT RATHER THAN BY READING IT:
    #
    #   1. A `.js` FILE IN THE LIBRARY WAS UNREADABLE. Marcel answers `text/javascript`, and
    #      `verify_same_origin_request` — an `append_after_action` that fires on ANY non-XHR
    #      JavaScript response — raised `InvalidCrossOriginRequest`. `fetch` sets no
    #      `X-Requested-With`, so `request.xhr?` is false for every SDK call; probed, and the addon
    #      got a **422 HTML error page** where its bytes should have been. (The same latent shape
    #      exists on `Files::BlobsController#show`, which serves Marcel's type too — out of scope here, but
    #      it is why the fix belongs in the CONTENT TYPE rather than in a `skip_forgery_protection`
    #      on this action.)
    #   2. …AND THAT SKIP WOULD HAVE BEEN THE WORSE FIX. It is what Tools::AddonAssetsController
    #      does, but the asset door
    #      serves the same static bundle to every viewer, so its residual leaks nothing. Here the
    #      body is a USER'S OWN FILE: with `text/javascript` and the same-origin guard skipped, a
    #      third-party page's `<script src>` would execute a library file in ITS origin and could
    #      read the contents out. `octet-stream` + `nosniff` makes that structurally impossible
    #      instead of relying on a guard, and needs no list of script-capable types to keep current
    #      — §14b's skip-list blind spot is what a list here would become.
    #
    # A bundle loses nothing it needs: it picked the file and knows what it asked for. It is also
    # why there is deliberately NO `host.files.blobUrl` helper — forced to attachment, this URL
    # cannot back an `<img src>`, so a helper would exist only to be a trap.
    #
    # DELIVERY IS CONSUMED EXACTLY AS Files::BlobsController#show CONSUMES IT — all three variants, NO
    # `else`. An unhandled variant raises NoMatchingPatternError, which is what a new Delivery
    # mechanism with no consumer here should do; a silent fallthrough would answer a blank 200 and
    # an addon would measure an empty file (§14a).
    #
    # ON S3, `Redirect` HANDS THE BROWSER A PRESIGNED URL AT THE OBJECT STORE — cross-origin, so a
    # `fetch` can only READ that response if the bucket's CORS policy allows this app's origin. That
    # is a real operator prerequisite on the s3 backend, stated in docs/addon-api-v1.md rather than
    # worked around: the alternative is streaming the bytes through Rails, which is the one thing
    # §15 exists to prevent. Chunk mode hits it only for a single-chunk file on an S3ChunkStore;
    # share mode never does.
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

    # 404, AND RESCUED INSIDE #show RATHER THAN LEFT TO THE CLASS-LEVEL `rescue_from
    # FileLayer::NotFound` (AddonDoor) — which answers 422 with "Your library refused that write."
    # That arm is
    # correct for the SAVE door, where NotFound means the port refused a write the caller could have
    # made differently; it is a lie on a read, whose request was well-formed and simply named
    # something that is not there. Same shape as Files::GeometriesController#show rescuing RecordNotFound
    # locally because the class-level handler is right for a different action (§14h).
    #
    # 404 rather than 422 for the second reason too: 422 says "your request was malformed", which
    # sends an addon author looking at their own code for a file the user deleted.
    #
    # ONE ANSWER FOR THREE CAUSES, deliberately: no such node, someone else's node, and a node whose
    # BYTES have gone (the port's own NotFound). Splitting them would make this endpoint report
    # whether a stranger's node id exists.
    def render_file_not_found
      render json: { error: "not_found", message: "No such file in your library." },
             status: :not_found
    end
  end
end
