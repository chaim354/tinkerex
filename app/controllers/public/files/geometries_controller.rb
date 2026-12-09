module Public
  module Files
    # GET /u/:handle/:slug/files/:id/geometry: where the Measure payload is, report-only.
    class GeometriesController < Public::BaseController
      # The poll never writes. The maker's own poll may enqueue, but anybody can call this one, and
      # `Enqueue.call` re-enqueues a failed row on every call (§14h): a stranger reloading a broken
      # file would enqueue a doomed render per poll. The enqueue lives on the page render instead
      # (Public::Files::ViewState, `retry_failed: false`).
      #
      # `head :not_found`, rescued locally, rather than the HTML 404 page: a JSON poller reads neither.
      def show
        pub = public_project!
        node = pub.deliverable!(params[:id])
        token = FileLayer.current.stat(pub.owner, node_id: node.node_id)&.content_token
        return render json: { status: "pending" } if token.nil?

        preview = Previews::Enqueue.current_preview(user: pub.owner, node_id: node.node_id,
                                                           name: node.name, version_id: token,
                                                           kind: "geometry")
        # No row yet is truthfully pending: the page render that sent this poller here enqueued one.
        return render json: { status: "pending" } if preview.nil?

        # The public preview route, never `url_for(preview.asset)`: the URL outlives the response,
        # and a blob URL would never expire or re-check permission. The route re-asks `deliverable!`
        # on fetch. `current_build?`, because a payload is data and an older build's is wrong.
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
