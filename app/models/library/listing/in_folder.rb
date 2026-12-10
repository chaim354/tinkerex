# One folder's children, scoped by `parent_node_id` (a node_id string, not the integer `id`), so it
# works on every backend. A `folder_id` that is absent or invalid is the library root.
class Library::Listing::InFolder < Library::Listing
  def flat? = false
  def truncated? = false
  def folder_paths = {}

  # `folder_id` is user input. Accepted only when it names a live `dir` this user owns; anything
  # else is the root (nil). The `user.nodes` scope is what makes a foreign id unfindable rather
  # than a leak. A String only: Rack hands `?folder[a]=x` over as Parameters, which the query
  # cannot cast, and `?folder[]=x` as an Array, which is a list of ids and not the one asked for.
  def folder
    return @folder if defined?(@folder)

    id = @folder_id.presence
    @folder = id.is_a?(String) ? user.nodes.present.find_by(node_id: id, kind: "dir") : nil
  end

  # The project that claims this folder, if any, so the menu offers "Open project" instead of a
  # verb that would be refused. Unscoped on status: an archived project still owns its folder.
  # One query, constant in N (page_query_budget_test.rb).
  def folder_project
    return @folder_project if defined?(@folder_project)

    @folder_project = folder && user.projects.find_by(folder_node_id: folder.node_id)
  end

  # The folder's 3D model, for the model strip. A project's claim wins.
  def folder_model
    return @folder_model if defined?(@folder_model)

    @folder_model = (folder && folder_project.nil?) ? Model.shown_in_folder(user, folder.node_id) : nil
  end

  # Only the name sort pages, because paging needs SQL to express the display order:
  #   - `type` is computed (see sort_key), and reproducing it in SQL means two dialects kept in step
  #     with FilesHelper#file_type_label forever.
  #   - `modified` reads the port's mtime, not `nodes.mtime`; swapping one for the other in an
  #     ORDER BY would silently change what "Modified" means per backend.
  # So a folder sorted by Type or Modified still loads whole.
  def paged? = sort == DEFAULT_SORT

  # The whole folder's stacks, never one page's, or a stack straddling a page edge would be two.
  def stacks
    @stacks ||= if stacking?
      Node::VersionStacks.in_folder(user, folder&.node_id, show_hidden: show_hidden?)
    else
      Node::VersionStacks::EMPTY
    end
  end

  # What a paged folder pages over: its figures, counted in SQL.
  def child_count = @child_count ||= scope.count

  def pages = paged? ? [ (child_count / FOLDER_PAGE.to_f).ceil, 1 ].max : 1

  # Clamped to a real page, so an out-of-range page never renders blank. `to_s` first: Rack hands
  # `?page[]=2` over as an Array, and `to_i` on it would raise.
  def page = paged? ? @requested_page.to_s.to_i.clamp(1, pages) : 1

  def figure_count = paged? ? child_count : figures.size
  def item_count = paged? ? child_count + stacks.folded : nodes.size

  private

  # The display filter goes on the scope, not on the `.order` chain, so `child_count` and the
  # pages count what is shown.
  def scope
    @scope ||= begin
      scope = user.nodes.present.where(parent_node_id: folder&.node_id).visible_entries(show_hidden?)
      # A paged folder pages figures: every stack member but its first (by the name order) leaves
      # the query, so the count and OFFSET count what the page draws and no page shifts.
      if paged? && stacks.stacks.any?
        scope = scope.where.not(node_id: stacks.stacks.flat_map { |stack| stack.node_ids - [ stack_anchor(stack) ] })
      end
      scope
    end
  end

  def page_rows
    @page_rows ||= if paged?
      scope.order(page_order).offset((page - 1) * FOLDER_PAGE).limit(FOLDER_PAGE).to_a
    else
      scope.order(kind: :desc, name: :asc).to_a
    end
  end

  # A paged folder is already ordered by SQL; one order, expressed once, so it is not re-sorted.
  def arrange(nodes) = paged? ? nodes : sort_nodes(nodes)

  # The stack member that stays in a paged folder's query: the one page_order puts first, by the
  # same two keys, so the stack takes its first member's place.
  def stack_anchor(stack)
    names = stack.members.sort_by { |member| [ member.name.downcase, member.name ] }
    (dir == "desc" ? names.last : names.first).node_id
  end

  # The name sort in SQL. It must match sort_nodes exactly or paging drops and duplicates rows across
  # page edges: directories last (`kind = 'dir'`, since a symlink counts as a file), then LOWER(name),
  # then `name` as a deterministic tie-break. Arel, not interpolation: `dir` comes from the query string.
  def page_order
    nodes = Node.arel_table
    descending = dir == "desc"
    name_key = Arel::Nodes::NamedFunction.new("LOWER", [ nodes[:name] ])
    [
      Arel::Nodes::Grouping.new(nodes[:kind].eq("dir")).asc,
      descending ? name_key.desc : name_key.asc,
      descending ? nodes[:name].desc : nodes[:name].asc
    ]
  end

  # The unpaged folder sorts in Ruby: "type" is the extension, and there is no portable SQL
  # expression for it across SQLite and Postgres.
  #
  # Ruby's sort is not stable, so the input index breaks ties (the query's name order, so ties stay
  # alphabetical). Direction negates the comparison rather than reversing the result, so ties stay
  # ascending either way, matching Flat#order_by's SQL.
  #
  # Directories go after files; a symlink is not a directory, so it groups with files.
  def sort_nodes(nodes)
    sign = (dir == "desc") ? -1 : 1
    ordered = nodes.each_with_index.sort { |(a, ai), (b, bi)|
      ((sort_key(a) <=> sort_key(b)) * sign).nonzero? || (ai <=> bi)
    }.map(&:first)
    files, dirs = ordered.partition { |node| !node.dir? }
    files + dirs
  end

  # Every branch must answer the same Ruby type for a key, or the comparison raises: a nil mtime is 0.
  # "type" must match the Type column's label (FilesHelper#file_type_label): the extension, or the
  # literal "symlink" for a symlink, so a symlink sorts as its own type and not inside the block of
  # the extension it ends in.
  def sort_key(node)
    case sort
    when "type"     then node.symlink? ? "symlink" : File.extname(node.name).downcase.delete(".")
    when "modified" then info_by_node[node.node_id]&.mtime || 0
    else                 node.name.downcase
    end
  end
end
