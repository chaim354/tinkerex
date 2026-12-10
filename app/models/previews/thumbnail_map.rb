module Previews
  # Resolve the current-content, current-build thumbnail for a set of node_ids, and enqueue the
  # ones that are missing. Degrade-safe.
  #
  # "Current" has one definition, `Enqueue.current_preview?`. If the backend is unreachable
  # (FetchError) the map is empty, so callers show a spinner rather than 503 a page of maker data,
  # and `Current.library_unreachable` is raised for the layout's banner. (`stat_all` is
  # catalog-only on all three adapters, so that cannot fire today; app/models/current.rb lists the
  # setters that can.)
  #
  # This is the one implementation; `Library::Listing` and every other grid call it rather than
  # keeping a copy of the rules below, so a door cannot silently lack one.
  #
  # The backfill lives here, not in the controllers, because its inputs are what this class
  # computes (the port's per-node `FileInfo` and the set of current rows); a controller would have
  # to re-derive both. A page render therefore writes on a GET. That is bounded
  # (BACKFILL_LIMIT), idempotent and best-effort; an adjacent call each caller must remember is
  # the shape that let callers diverge.
  class ThumbnailMap
    # How many missing thumbnails one page render may enqueue. It bounds a page whose row count is
    # not user-shaped (a library indexed before previews existed has files and no rows). A budget,
    # not a correctness limit: the rows this pass creates make the next visit skip them.
    BACKFILL_LIMIT = 100

    # Callers hold node ids only, so the port call is made here. The backfill is unconditional at
    # this door: every caller is a page render whose spinners must resolve. A caller that must not
    # write already holds the port's answer and uses `from_info`.
    def self.for(user, node_ids)
      ids = node_ids.compact.uniq
      info =
        if ids.empty?
          {}
        else
          begin
            FileLayer.current.stat_all(user, node_ids: ids)
          rescue FileLayer::FetchError
            Current.library_unreachable = true
            {}
          end
        end
      from_info(user, ids, info, backfill: true)
    end

    # For a caller that already holds the port's answer (`Library::Listing` passes its
    # `info_by_node`), so the port is not stat'd twice per request.
    #
    # `backfill:` is required, not defaulted, because the two callers disagree and the wrong answer
    # is silent: `Library::Listing#thumb_by_node` must self-heal, `Files::ThumbnailsController#index`
    # must not, since it is polled every few seconds and would write on every tick.
    #
    # `node_ids` is walked in order, so the budget goes to what the user sees first.
    def self.from_info(user, node_ids, info, backfill:)
      map = new(previews: previews_for(user, info))
      backfill!(user, node_ids, info, map) if backfill
      map
    end

    # The rows for these nodes' current content and current renderer build, in one query.
    #
    # A row from an older renderer is not "existing". Counting it would make the backfill skip it,
    # so a renderer bump would never reach thumbnails, and the old picture would be served as
    # current (§14h).
    #
    # Filtered in Ruby, not SQL, because the current revision depends on each node's filename.
    # Still one query (page_query_budget_test.rb asserts constancy in N). Both staleness axes are
    # asked of `Enqueue`, which owns them, never half-restated here.
    #
    # Keyed on `node_id` alone, which is complete: there is one row per (user, node, kind)
    # (`idx_previews_unique`), and this query fixes the user and the kind.
    #
    # The picture is loaded with the row (`with_attached_asset`): every ready cell asks
    # `showable?` and `preview_src`, which otherwise cost two queries per cell. Every caller is a
    # grid of such cells, so the load belongs here once.
    def self.previews_for(user, info)
      user.previews
          .with_attached_asset
          .where(kind: "thumbnail", node_id: info.keys)
          .select do |p|
            fi = info[p.node_id]
            Previews::Enqueue.current_preview?(p, name: fi&.name,
                                                         version_id: fi&.content_token)
          end
          .index_by(&:node_id)
    end

    # Lazy backfill. The eager seams (upload, scan) only cover files that arrive after a feature
    # ships, and a bumped renderer leaves rows worse than none. Without this, a cell spins forever:
    # the thumbnails poll omits a node with no row, and the client gives up still spinning.
    #
    # Renderable files only: a name no renderer handles gets no row and renders as a static icon.
    # Directories are judged by the port's `kind` (a folder named `models.stl` is still a folder).
    #
    # A current row is asked one more question, `Enqueue.needs_job?`, so a row whose job was lost
    # reaches the stalled heal instead of spinning forever. `retry_failed: false`: a page render
    # must not re-queue every failed render it shows.
    #
    # New rows are deliberately not merged into the map: the view sees nil and shows a spinner,
    # which is truthful because a job is coming.
    def self.backfill!(user, node_ids, info, map)
      budget = BACKFILL_LIMIT
      node_ids.each do |node_id|
        break if budget.zero?

        fi = info[node_id]
        next if fi.nil? || fi.kind != "file" || fi.content_token.nil?

        renderer = Previews::Registry.for_filename(fi.name)
        next if renderer.nil?
        revision = Previews::Enqueue.revision_for(renderer, "thumbnail")
        next unless Previews::Enqueue.needs_job?(map.thumb(node_id), version_id: fi.content_token,
                                                        revision:, retry_failed: false)

        Previews::Enqueue.call(user:, node_id:, name: fi.name, version_id: fi.content_token)
        budget -= 1
      end
    end
    private_class_method :previews_for, :backfill!

    def initialize(previews:)
      @previews = previews
    end

    # The Preview for a node's current content and current build, or nil (nil => spinner in
    # _thumb). Every row here has already passed `Enqueue.current_preview?`.
    def thumb(node_id) = @previews[node_id]
  end
end
