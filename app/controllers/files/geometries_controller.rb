module Files
  # The Measure view's coordinate payload for one file.
  class GeometriesController < ApplicationController
    include FileLayerRescues

    # GET /files/:id/geometry (JSON). Enqueue-and-report, not render-and-wait: parsing reads the
    # whole file (a photo-engraving .lbrn2 can be tens of MB), and the job already owns the size
    # ceiling, the FetchError retry policy and the version-race guard.
    #
    # Same response shape as Files::ThumbnailsController#index, and never a redirect: the class-level
    # RecordNotFound rescue answers an html request with a 302, which a JSON poller cannot read, so it
    # is caught locally below.
    #
    # Looks up the existing row before calling Enqueue, never calls it unconditionally: Enqueue.call
    # resets a `failed` row to pending, so calling it on every poll would re-enqueue a doomed render
    # forever and make the "failed" branch below unreachable. Enqueue runs only when nothing current
    # exists or the row's job was lost.
    def show
      node = current_user.nodes.present.find_by!(node_id: params[:id])
      token = FileLayer.current.stat(current_user, node_id: node.node_id)&.content_token
      return render json: { status: "pending" } if token.nil?

      # `current_preview` checks both staleness axes, superseded content and an older renderer
      # revision; either is stale, not terminal, so it misses and the build below re-renders. A
      # revision bump therefore also un-sticks a `failed` row, which is right: the code that failed
      # is not the code running now.
      #
      # Unlike FileViewer#current_thumbnail, which keeps showing an older picture through a
      # renderer-only rebuild, this serves a row only when `current_build?`. Geometry is the data the
      # client measures from, so an older build is wrong, not merely old. §14h forbids unifying them.
      preview = Previews::Enqueue.current_preview(user: current_user, node_id: node.node_id,
                                                         name: node.name, version_id: token,
                                                         kind: "geometry")
      # Nothing current, or a current row whose job was lost: build and say "pending" without
      # consulting the status. `retry_failed: false` keeps the `failed` branch below reachable.
      revision = preview && Previews::Enqueue.revision_for_name(node.name, preview.kind)
      if preview.nil? || Previews::Enqueue.needs_job?(preview, version_id: token, revision:,
                                                             retry_failed: false)
        Previews::Enqueue.call(user: current_user, node_id: node.node_id,
                                      name: node.name, version_id: token, kind: "geometry")
        return render json: { status: "pending" }
      end
      # `current_build?`, never `showable?`: a `rebuilding` row still holds the older build's payload.
      return render json: { status: "ready", url: url_for(preview.asset) } if preview.current_build?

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
