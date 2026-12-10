# Every match in the library for a type filter, a search, or both. No folder, no pages: it is
# capped at FLAT_LIMIT and says so (`truncated?`).
class Library::Listing::Flat < Library::Listing
  def flat? = true
  def paged? = false
  def pages = 1
  def page = 1

  # No folder, so nothing to adopt and no model strip.
  def folder = nil
  def folder_project = nil
  def folder_model = nil

  def match_count = @match_count ||= scope.count
  def truncated? = match_count > FLAT_LIMIT

  # A stack never crosses a folder, so a flat listing's stacks are built from the rows this page
  # holds. Past FLAT_LIMIT a stack may be missing members, which the truncation banner owns up to.
  def stacks
    @stacks ||= if stacking?
      Node::VersionStacks.for_nodes(user, page_rows.select(&:file?).map(&:node_id))
    else
      Node::VersionStacks::EMPTY
    end
  end

  def figure_count = match_count - stacks.folded
  def item_count = match_count

  # node_id -> "cad/sub" for the Folder column. One query for the user's dirs, never a parent walk
  # per row. `path_for` answers nil for an unresolvable chain, which the page renders as "Library"
  # rather than a made-up path.
  def folder_paths
    @folder_paths ||= begin
      tree = Library::Tree.new(user)
      nodes.to_h { |node| [ node.node_id, tree.path_for(node.parent_node_id) ] }
    end
  end

  private

  # Filters go on the scope, not on the `.order` below, so `match_count` counts the rows shown.
  # The extension match is Node.with_extension's, shared with Files::PlacesController, so the
  # filter and a place cannot disagree.
  def scope
    @scope ||= begin
      scope = (exts.any? ? user.nodes.present.with_extension(exts) : user.nodes.present).visible_entries(show_hidden?)
      # LOWER on both sides: LIKE is case-insensitive on SQLite and not on Postgres (§14e).
      # `ESCAPE '\'` is load-bearing: SQLite has no default escape character, so without it the
      # backslashes sanitize_sql_like inserts match literally and a search for "%" finds nothing.
      scope = scope.where("LOWER(name) LIKE ? ESCAPE '\\'", "%#{Node.sanitize_sql_like(query.downcase)}%") if query
      scope
    end
  end

  # Ordered by the user's sort in SQL, because under a LIMIT the order selects the rows. The "type"
  # ranking needs active extensions, so a search without types sorts by name.
  def page_rows
    @page_rows ||= begin
      key = (exts.empty? && sort == "type") ? "name" : sort
      scope.order(order_by(key)).limit(FLAT_LIMIT).to_a
    end
  end

  # Already in the user's order.
  def arrange(nodes) = nodes

  # The ORDER BY. Under a LIMIT the order selects which rows appear, so it must be the user's sort
  # in SQL, never a name order re-sorted in Ruby. "type" ranks with a CASE over the active
  # extensions, which this shape knows; InFolder does not, so it sorts in Ruby. The CASE and the
  # WHERE must agree about what "ends in .stl" means, so both read Node's one clause and pattern.
  def order_by(key)
    direction = (dir == "desc") ? "DESC" : "ASC"
    # Ties: bare `name` ascending, matching InFolder's `order(name: :asc)` so the two shapes agree
    # (change both together), then `node_id` to make the order total (names repeat across folders).
    tail = "name ASC, node_id ASC"
    sql, *args =
      case key
      when "modified"
        # A NULL sorts first on SQLite and last on Postgres; InFolder#sort_key reads nil as 0 too.
        [ "COALESCE(mtime, 0) #{direction}, #{tail}" ]
      when "type"
        ranked = exts.sort
        whens = ranked.each_with_index.map { |_, i| "WHEN #{Node::LIKE_EXT} THEN #{i}" }
        # The ELSE is unreachable but required: a CASE without one yields NULL, which sorts
        # differently on SQLite and Postgres.
        [ "CASE #{whens.join(' ')} ELSE #{ranked.size} END #{direction}, #{tail}",
          *ranked.map { |ext| Node.like_ext_pattern(ext) } ]
      else
        # LOWER, because InFolder#sort_key downcases.
        [ "LOWER(name) #{direction}, #{tail}" ]
      end
    Arel.sql(ActiveRecord::Base.sanitize_sql_array([ sql, *args ]))
  end
end
