module Public
  # GET /u/:handle: a maker's public projects.
  #
  # `publicly_listed`, not `published`: an unlisted project is reachable by its link and must never
  # appear on a list. The two scopes read alike and mean opposite things here.
  class UsersController < BaseController
    # The page size bounds what one anonymous request costs (every card stats a node and renders a
    # cover). The same as Public::ExploreController::PAGE, since both render the same card grid.
    PAGE = 60

    def show
      @owner = owner!
      scope = @owner.projects.publicly_listed
      # The head shows the total, not this page's size, so one COUNT, constant in N.
      @total = scope.count
      @pages = [ (@total.to_f / PAGE).ceil, 1 ].max
      @page = requested_page
      # Past the last page is a 404, not an empty page, so a crawler cannot walk forever. Page 1
      # always exists, so an empty maker still renders.
      raise ActiveRecord::RecordNotFound if @page > @pages

      # `:file_attachments` is load-bearing: Project#cover_node_id falls back to them, a query per
      # card without it (page_query_budget_test.rb). `:user` is not needed: loading through
      # `@owner`'s association already sets it on every row. Rebuilt from `Project.where`, it would be.
      #
      # `id: :desc` is the tie-break, not decoration: equal `updated_at` values would let page 1 and
      # page 2 disagree on order, duplicating one project and dropping another. SQLite happens to
      # hide this, so no test catches its removal; Postgres does not.
      @projects = scope.includes(:tags, :file_attachments)
                       .order(updated_at: :desc, id: :desc)
                       .limit(PAGE).offset((@page - 1) * PAGE).to_a
      # One ThumbnailMap for the page, possible because the page has one owner. `.for` backfills, so
      # a visit starts the render for a project nobody has opened. The view shows ready rows only:
      # the thumbnail poll is session-authed.
      #
      # Only covers the project may show: `cover_node_id` can name any file in the library, so the
      # card asks the same rule the project page does (`permitted_cover_ids`, batched).
      @cover_ids = Project.permitted_cover_ids(@owner, @projects)
      @covers = Previews::ThumbnailMap.for(@owner, @cover_ids.values.uniq)
    end

    private

    # Anything not a positive integer is page 1, never an error. `to_s` first: Rack hands
    # `?page[]=2` over as an Array, and `to_i` on it would be an anonymous 500. Read from params,
    # never the session: nothing on a public page may read who is asking (§14d).
    def requested_page
      n = params[:page].to_s.to_i
      n < 1 ? 1 : n
    end
  end
end
