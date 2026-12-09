module Tools
  # GET /tools/:key/states/:id/revisions: one saved state's history, newest first.
  class AddonStateRevisionsController < BaseController
    include AddonDoor

    # Resolved through AddonDoor#find_addon_state, the same lookup the save door writes through, so
    # the read and the write cannot disagree about which rows are this addon's. Its type allowlist is
    # inert for a route-segment id, and taken anyway so no caller has to decide whether it needs it.
    #
    # The association is ordered oldest-first (the writer's `maximum(:revision)`) and reversed here,
    # so there is no second ORDER BY literal to keep in step.
    #
    # The refusal is the save door's own (render_no_such_state), not a bare 404: it is the same
    # condition, and one condition must have one answer (§14a). Unknown, another user's and another
    # addon's ids answer the same bytes, so nothing discloses which ids exist. `find` would land on
    # Rails' HTML error page, which a `fetch` caller cannot read.
    #
    # Unbounded on purpose: a `limit` without paging is a silent truncation, which a bundle cannot
    # tell from a design saved N times (§14b). Human save frequency is what bounds it. If that stops
    # holding, the fix is paging (a cursor plus `has_more`), not a bare limit; change the lazy-loading
    # argument in config/routes.rb with it.
    def index
      state = find_addon_state(params[:id])
      return render_no_such_state if state.nil?

      render json: state.revisions.reverse_order.map { |r|
        { revision: r.revision, data: r.data, created_at: r.created_at }
      }
    end
  end
end
