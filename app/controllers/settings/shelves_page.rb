module Settings
  # The Shelves page's data, for every controller that renders it. Shelves, ShelfGroups and
  # FilingRules all post from that page, and a refusal from any of them re-renders it with 422, the
  # error and typed value in the form they came from.
  #
  # The refused record rides in its own ivar (@new_shelf, @failed_shelf, @new_group, @failed_group,
  # @new_rule, @failed_rule), never @shelf, @shelf_group or @filing_rule: the page's scoped
  # `form_with url:` forms fall back to those names, so a refused record there would refill an
  # unrelated form.
  #
  # One query per table, grouped in memory, never a query per shelf (page_query_budget_test.rb).
  module ShelvesPage
    private

    def load_shelves_page
      current_user.ensure_default_shelves!
      @groups = current_user.shelf_groups.order(:position, :name).to_a
      shelves = current_user.shelves.order(:position, :name).to_a
      @ungrouped = shelves.reject(&:shelf_group_id)
      @by_group = shelves.select(&:shelf_group_id).group_by(&:shelf_group_id)
      @by_folder = current_user.filing_rules.order(:ext).to_a.group_by(&:folder)
      @shelf_names = shelves.map(&:name)
    end

    def render_shelves_refusal
      load_shelves_page
      render "settings/shelves/index", status: :unprocessable_entity
    end
  end
end
