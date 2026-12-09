module Files
  # THE GRID'S THUMBNAIL POLL, split out of FilesController (its `thumbnails` action until the REST
  # refactor, 2026-12-09); the route, helper and wire are unchanged.
  class ThumbnailsController < ApplicationController
    include FileLayerRescues

    # GET /files/thumbnails?ids=a,b,c (JSON) — the current-version thumbnail state for each node id,
    # for the grid's poll-until-ready. Session-authed (this is the web UI, not the device-token v1
    # API), user-scoped. Shape: { "<node_id>": { status:, url: } }. A node with no thumbnail row is
    # simply absent from the payload.
    #
    # `backfill: false`, and it is the one caller that opts out. This runs every 2 seconds for up to
    # 40 tries per open page; enqueueing here would be a per-node write on every tick for work the
    # page render that produced these spinners has already done. The rows it is polling for are the
    # ones FilesController#index created.
    def index
      ids = params[:ids].to_s.split(",").first(200) # bound the batch
      nodes = current_user.nodes.present.where(node_id: ids).to_a
      info = FileLayer.current.stat_all(current_user, node_ids: nodes.map(&:node_id))
      map = Maker::Previews::ThumbnailMap.from_info(current_user, nodes.map(&:node_id), info,
                                                   backfill: false)

      # A NODE WITH NO ROW MUST STILL GET AN ANSWER, AND THIS LINE IS WHY THE SPINNER USED TO RUN
      # FOREVER. This was `next unless p`, which OMITS the key — and `thumbs_controller`'s
      # `if (!entry) continue` then leaves that cell spinning AND in the poll set, so it burned all
      # 40 tries and the spinner stayed on screen permanently afterwards. The failure has been worked
      # around THREE times at the callers (`_list`, `_grid`, and `_hero_poster`, whose comment
      # describes this exact loop), and was still live in `projects/_attachment_group`, which renders
      # a poll cell for any attachment. Answering here fixes every caller at once, including the two
      # cover cards that hold no filename and so cannot guard themselves.
      #
      # THE TWO NO-ROW CASES ARE NOT THE SAME QUESTION, and collapsing them would trade a hung
      # spinner for a wrong one:
      #   - nothing will EVER render this name (no renderer, or the node is not live) -> `unsupported`,
      #     a terminal answer the client resolves to a static badge. A tombstone lands here too, which
      #     is what `_hero_poster` had to guard against by hand.
      #   - the name IS renderable and the row simply has not been created yet -> OMIT, so the client
      #     keeps polling. `backfill: false` above means this door never creates one, so saying
      #     "unsupported" here would freeze a thumbnail that is genuinely on its way.
      #
      # A ROW WITH A PICTURE ANSWERS `ready`, A REBUILD INCLUDED — `Maker::Preview#wire_status`, the
      # mapping the v1 API answers by too, so the two wires cannot drift apart. The poll asks "is there
      # something to show in this cell yet?", and an older build's picture of this same content is
      # that; a `rebuilding` status on this wire would match neither of thumbs_controller.js's arms and
      # leave the cell polling until it gave up and drew "Preview not supported" over a picture it had.
      live = nodes.index_by(&:node_id)
      out = ids.each_with_object({}) do |id, h|
        node = live[id]
        preview = node && map.thumb(id)
        if preview
          h[id] = { status: preview.wire_status, url: (url_for(preview.asset) if preview.servable?) }
        elsif node.nil? || Maker::Previews::Registry.for_filename(node.name).nil?
          h[id] = { status: "unsupported", url: nil }
        end
      end
      render json: out
    end
  end
end
