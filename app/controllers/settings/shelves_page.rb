module Settings
  # The Shelves page's data, for every controller that renders it. Shelves and FilingRules both post
  # from that page, and a refusal from either re-renders it with 422, the error and typed value in
  # the form they came from.
  #
  # The refused record rides in its own ivar (@new_shelf, @new_rule, @failed_rule), never @shelf or
  # @filing_rule: the page's scoped `form_with url:` forms fall back to those names, so a refused
  # record there would refill an unrelated form.
  #
  # One query per table, grouped in memory, never a query per shelf (page_query_budget_test.rb).
  module ShelvesPage
    private

    def load_shelves_page
      current_user.ensure_default_shelves!
      @shelves = current_user.shelves.order(:position, :name).to_a
      @by_folder = current_user.filing_rules.order(:ext).to_a.group_by(&:folder)
      @shelf_names = @shelves.map(&:name)
    end

    def render_shelves_refusal
      load_shelves_page
      render "settings/shelves/index", status: :unprocessable_entity
    end
  end
end
