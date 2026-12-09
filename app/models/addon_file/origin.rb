# Which saved addon state produced a library node: the reverse of AddonFile, resolved for a whole
# page of nodes at a fixed cost.
#
# A missing node is an absent key, never a raise and never a nil value, as the port's `stat_all`
# (CLAUDE.md §14a): the caller holds a list, and a raise would 404 a page over one ordinary file.
#
# The query count must be constant in N: FilesController#index can list thousands of nodes, and
# page_query_budget_test.rb asserts constancy (growth is the defect). This never touches the port,
# so its cost is the same on every backend.
#
# This class does not know which addon page to open. Mapping a state to a route needs
# Addons::Registry, a network fetch behind a cache; doing it here would turn an addon-source
# outage into a slow Files page for a user who never opened /tools. `link_for` takes the index as
# an argument and is reached only after `for` has found a hit; origin_test.rb asserts zero fetches.
module AddonFile::Origin
  module_function

  # Returns { node_id => AddonState }. Absent keys for nodes no addon produced.
  #
  # Two single-table queries when something matched, one when nothing did, never a join. A join
  # costs nothing in statement count (the preload makes it two anyway), but SQLite plans it from
  # `addon_states` on `user_id`, so its cost grows with the user's saved-state count inside one
  # statement, invisible to any query-count test, and is paid in full even when it returns zero
  # rows (the common case). Its plan also varies with table size and ANALYZE stats; these two
  # indexed single-table lookups do not, which `addon_origin_test.rb`'s plan assertion pins. An
  # `INDEXED BY` hint would be SQLite-only (§14e). The Postgres half is reasoned, not measured.
  def for(user:, node_ids:)
    ids = Array(node_ids).compact.uniq
    # The contract, not the thing that makes zero queries true: Rails already skips `pluck` on
    # `where(node_id: [])`. It also catches `Array(nil)`.
    return {} if ids.empty?

    # Ordered so the answer is stable, because two states can claim one node (an overwrite rewrites
    # a node another state produced, and the older row stays on purpose). `to_h` keeps the last
    # entry, so the most recently created claim wins. A deterministic choice, not a claim about who
    # wrote the bytes last. No test can pin the order (SQLite returns rowid order anyway); it guards
    # against a planner that reorders.
    claims = AddonFile.where(node_id: ids).order(:id).pluck(:node_id, :addon_state_id)
    return {} if claims.empty?

    # The tenant scope, and it is the whole guard: the lookup above is deliberately unscoped to
    # keep its plan fixed, so only this `user_id` stops another user's row being answered. There
    # is no adapter re-scoping underneath; addon_origin_test.rb mutation-checks this line.
    states = AddonState.where(id: claims.map(&:last).uniq, user_id: user.id).index_by(&:id)
    claims.filter_map { |node_id, state_id|
      state = states[state_id]
      [ node_id, state ] if state
    }.to_h
  end

  # The addon page that opens this state, as {url:, title:}, or nil.
  #
  # `addons` is `Registry.all`, passed in rather than fetched here: Registry.all is a manifest
  # fetch behind a cache, so a page of nodes fetches it once, and a library with no addon output
  # never reaches this method at all. An addon-source outage then cannot slow a Files page for
  # someone who never opened /tools. addon_origin_surfaces_test.rb drives that with a counting
  # double.
  #
  # Both values come back together because this is the one place that knows which addon was
  # chosen; re-deriving the title from the URL would be one value derived from another.
  #
  # Prefer an exact `key` match, then `states_key`, so output saved under a predecessor's key opens
  # in the successor addon that took over its namespace. Two cases are imperfect, neither a wrong
  # write: two addons sharing a states_key is a deterministic guess (possibly the sibling's page),
  # and an addon whose own states_key has diverged from its key opens the right page un-prefilled.
  # Both are safe because Tools::AddonsController re-resolves `?state=` through
  # `for_addon(states_key)`, which is the authority.
  #
  # nil is a real answer and the caller must drop the node, not guess a path: no addon claims the
  # key when a manifest was withdrawn, the addon source is down, or this deployment does not serve
  # that addon. A link would be a 404.
  def link_for(state, addons:)
    addon = addons.find { |a| a.key == state.addon_key } ||
            addons.find { |a| a.states_key == state.addon_key }
    return nil if addon.nil?

    { url: Rails.application.routes.url_helpers.tools_addon_path(addon.key, state: state.id),
      title: addon.title }
  end
end
