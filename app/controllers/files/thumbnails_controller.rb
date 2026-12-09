module Files
  # The grid's thumbnail poll.
  class ThumbnailsController < ApplicationController
    include FileLayerRescues

    # GET /files/thumbnails?ids=a,b,c (JSON): { "<node_id>": { status:, url: } } for the grid's
    # poll-until-ready.
    #
    # `backfill: false`, the one caller that opts out: this runs every 2 seconds per open page, and
    # the page render that drew these spinners already created the rows.
    def index
      ids = params[:ids].to_s.split(",").first(200) # bound the batch
      nodes = current_user.nodes.present.where(node_id: ids).to_a
      info = FileLayer.current.stat_all(current_user, node_ids: nodes.map(&:node_id))
      map = Previews::ThumbnailMap.from_info(current_user, nodes.map(&:node_id), info,
                                                   backfill: false)

      # A node with no row must still get an answer when nothing will ever render it, or the client
      # spins and polls until it gives up. The two no-row cases differ and must not be collapsed:
      #   - nothing will ever render this name (no renderer, or not live, a tombstone included) ->
      #     `unsupported`, a terminal answer the client draws as a static badge.
      #   - the name is renderable and the row is not made yet -> omitted, so the client keeps
      #     polling. Saying "unsupported" would freeze a thumbnail that is on its way.
      #
      # A row with a picture answers `ready`, a rebuild included, through Preview#wire_status, the
      # mapping the v1 API uses too. A `rebuilding` status would match neither of thumbs_controller.js's
      # arms and end as "Preview not supported" over a picture it had.
      live = nodes.index_by(&:node_id)
      out = ids.each_with_object({}) do |id, h|
        node = live[id]
        preview = node && map.thumb(id)
        if preview
          h[id] = { status: preview.wire_status, url: (url_for(preview.asset) if preview.servable?) }
        elsif node.nil? || Previews::Registry.for_filename(node.name).nil?
          h[id] = { status: "unsupported", url: nil }
        end
      end
      render json: out
    end
  end
end
