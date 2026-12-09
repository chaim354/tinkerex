module Public
  module Files
    # GET /u/:handle/:slug/files/:id/geometry — the Measure payload's location, report-only.
    class GeometriesController < Public::BaseController
      # THE POLL, AND IT NEVER WRITES. ::Files::GeometriesController#show enqueues when it finds no current row
      # (or one whose job was lost), which is right for a door only the file's owner can open and wrong
      # for one anybody can: a `failed` row is re-enqueued by `Enqueue.call`'s default on EVERY call
      # (§14h), so a stranger reloading a broken file would enqueue a doomed render per poll. The
      # enqueue lives on the page render (Public::Files::ViewState) instead, with `retry_failed: false` so it fires once per
      # (content, renderer build) and once per STALLED_AFTER for a lost job — the same split
      # `Maker::Previews::ThumbnailMap`'s required `backfill:` flag draws between `FilesController#index`
      # (self-heals) and `::Files::ThumbnailsController#index` (polled every 2 s, must not write).
      #
      # `head :not_found` RATHER THAN THE PAGE'S 404, and rescued LOCALLY for ::Files::GeometriesController#show's
      # reason: a JSON poller handed an HTML body reads neither a status key nor a 404.
      def show
        pub = public_project!
        node = pub.deliverable!(params[:id])
        token = FileLayer.current.stat(pub.owner, node_id: node.node_id)&.content_token
        return render json: { status: "pending" } if token.nil?

        preview = Maker::Previews::Enqueue.current_preview(user: pub.owner, node_id: node.node_id,
                                                           name: node.name, version_id: token,
                                                           kind: "geometry")
        # NO ROW YET IS `pending`, TRUTHFULLY: the page render that sent this poller here enqueued one.
        return render json: { status: "pending" } if preview.nil?

        # THE PUBLIC PREVIEW ROUTE, NOT `url_for(preview.asset)` (hardening, 2026-09-08;
        # tinkerex#278). The URL this poller hands measure_controller.js outlives the response, so a
        # blob URL here is the same never-expiring, permission-free link the thumbnails were — and
        # this one is the whole Measure payload. Public::Files::PreviewsController re-asks `deliverable!` when it is fetched,
        # which is what makes a payload stop answering when its project stops being public.
        # `current_build?` for ::Files::GeometriesController#show's reason: this is data, not a picture.
        if preview.current_build?
          return render json: { status: "ready", url: pub.preview_url_for(node.node_id, kind: "geometry") }
        end

        case preview.status
        when "failed", "unsupported"
          render json: { status: preview.status, error: preview.error }
        else
          render json: { status: "pending" }
        end
      rescue ActiveRecord::RecordNotFound
        head :not_found
      end
    end
  end
end
