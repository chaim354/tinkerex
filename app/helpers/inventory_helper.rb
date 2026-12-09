module InventoryHelper
  # What narrows the list. "All" drops exactly these, and is lit exactly when none is set.
  INVENTORY_FACETS = %i[category low tag supplier location].freeze

  # The index page's filter state, built once. Every chip, the toolbar form's hidden fields and the
  # sort headers start from this hash and state only their difference (`merge`, `except`), so they
  # cannot disagree about what is carried. A new facet is one key here.
  #
  # Only what is set is in it, so a first visit stamps nothing on a link. `sort` and `dir` are the
  # request's own, not the normalized @sort/@dir, which are always concrete and would stamp
  # `&sort=name&dir=asc` on every chip. Supplier and location are the resolved ones: a foreign id
  # names nothing to carry.
  def inventory_filters
    @inventory_filters ||= {
      q: @q.presence, category: @category, low: (@low ? 1 : nil), tag: @tag,
      sort: (params[:sort].presence if params[:sort].is_a?(String)),
      dir: (params[:dir].presence if params[:dir].is_a?(String)),
      **inventory_place_params
    }.compact
  end

  # A sortable column header, the same shape as FilesHelper#sort_header but reading @sort/@dir off
  # the controller, since this index has one params set.
  def inventory_sort_header(label, key, col: nil)
    active = @sort == key
    next_dir = (active && @dir == "asc") ? "desc" : "asc"
    arrow = active ? (@dir == "asc" ? " ▲" : " ▼") : ""
    aria  = active ? (@dir == "asc" ? "ascending" : "descending") : "none"
    tag.th("aria-sort": aria, class: [ ("sorted" if active), col ].compact.join(" ").presence) do
      link_to("#{label}#{arrow}", inventory_items_path(inventory_filters.merge(sort: key, dir: next_dir)))
    end
  end

  # The supplier and location facets, composable like `tag`; "All" is the one control that drops them.
  def inventory_place_params
    { supplier: @supplier&.id, location: @location&.id }.compact
  end

  # One quantity, the way every inventory surface prints it: up to three decimals, no trailing zeros.
  def inventory_quantity(value)
    number_with_precision(value, precision: 3, strip_insignificant_zeros: true)
  end
end
