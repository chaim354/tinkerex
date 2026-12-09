module Tools
  # GET /tools/:key/states/:id/revisions — one saved state's history.
  class AddonStateRevisionsController < BaseController
    include AddonDoor

    # GET /tools/:key/states/:id/revisions — ONE saved item's history, newest first.
    #
    # RESOLVED THROUGH AddonDoor#find_addon_state, THE SAME LOOKUP THE SAVE DOOR WRITES THROUGH — a
    # state
    # this addon could not list is not a state whose history it may read, and the read and the write
    # must not disagree about which rows are this addon's, or the two answers drift the moment
    # `states_key` diverges from `key`.
    #
    # THE TYPE ALLOWLIST INSIDE IT IS INERT FOR THIS CALLER AND IS TAKEN ANYWAY. `params[:id]` here
    # comes from a ROUTE SEGMENT, which is always a String and cannot be overridden by a query
    # string (`?id[]=…` is ignored), so there is no Array or Hash to refuse. Routing through the
    # shared lookup regardless costs nothing and means no future caller has to work out whether ITS
    # id needs the guard — working that out per call site is exactly how the gap between the save
    # door and the deep link opened in the first place.
    #
    # NEWEST FIRST, WHICH IS WHY THE ASSOCIATION IS ORDERED OLDEST-FIRST AND REVERSED HERE rather
    # than the other way round: a reader wants the latest snapshot at the top of a list, and a
    # writer wants `maximum(:revision)` off the natural order. `reverse_order` flips the
    # association's own ORDER BY, so there is no second literal to keep in step with it.
    #
    # THE REFUSAL IS THE SAVE DOOR'S OWN (AddonDoor#render_no_such_state), NOT A BARE
    # `head :not_found`. It
    # is the identical condition — an id that does not resolve under this addon's states_key for
    # this user — and §14a's recorded failure shape is one condition with two answers. It also
    # keeps the endpoint honest about disclosure: unknown, another user's and another addon's all
    # answer the same bytes, so this cannot report which state ids exist or who owns them. `find_by`
    # plus an explicit render rather than `find` for that same reason, and because the
    # `rescue_from` arms in AddonDoor do not cover RecordNotFound — it would land on Rails' own HTML
    # error
    # page, which is not an answer a `fetch` caller can read.
    #
    # UNBOUNDED, AND THAT IS A DECISION RATHER THAN AN OVERSIGHT — it is the whole history, every
    # revision, each carrying its full `data` snapshot. A `limit(N)` was considered and REFUSED: a
    # cap without paging is a SILENT TRUNCATION, which §14b names in terms as the failure where a
    # bounded surface reads as "covered everything" when it did not. A bundle handed a history that
    # quietly stops at N cannot tell that from a design saved N times, and there is no `truncated`
    # flag and no cursor to tell it — so the cap would trade an unbounded response for a wrong one.
    # Paging is out of scope for this arc and the spec excludes it for /states too.
    #
    # WHAT ACTUALLY BOUNDS IT IS HUMAN SAVE FREQUENCY: a revision costs a deliberate save of one
    # design by one person, so a history reaching a size that matters means somebody saved that
    # design thousands of times. IF THAT EVER STOPS BEING TRUE — an addon that saves on a timer, an
    # import that replays a history — the fix is PAGING (a cursor plus a `has_more`), not a bare
    # limit. Change this and change the lazy-loading argument in config/routes.rb with it.
    def index
      state = find_addon_state(params[:id])
      return render_no_such_state if state.nil?

      render json: state.revisions.reverse_order.map { |r|
        { revision: r.revision, data: r.data, created_at: r.created_at }
      }
    end
  end
end
