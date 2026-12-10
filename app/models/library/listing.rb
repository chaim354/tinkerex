# What the Files page lists, and everything its rows are drawn from. One of two shapes, chosen by
# `.for`: one folder's children (InFolder), or every match in the library (Flat) when a type filter
# or a search is active. A filter or a search is a question about the whole library, so that shape
# ignores the folder rather than intersecting with it.
#
# The request's folder, page and selection arrive as raw input and are validated here, so no caller
# can hand the page a row it does not draw. The sort arrives already whitelisted against SORTS and DIRS.
#
# Every reader is memoised, so a template may ask as often as it likes: no query runs twice, and
# none runs per row (page_query_budget_test.rb asserts the counts are constant in N).
#
# Size and mtime come from the port's `stat_all`, never a loop over `stat` (one query per row). A
# node tombstoned between the two reads has no key in the answer and is dropped from `nodes`, so one
# vanished row never 404s the page and `info_by_node` is never nil for a row the page draws.
class Library::Listing
  # The orders a listing can be put in.
  SORTS = %w[name type modified].freeze
  DEFAULT_SORT = "name".freeze
  DIRS = %w[asc desc].freeze
  DEFAULT_DIR = "asc".freeze

  # Rows per folder page. The cost of a big folder is per-row rendering, so the fix is fewer rows.
  # Paged, not capped: a capped folder would hide children with no way to reach them.
  FOLDER_PAGE = 250

  # The flat shape's cap. The truncation is announced: a silent cut would read as "that's all your STLs".
  FLAT_LIMIT = 2000

  # `exts` is the validated type filter and `query` the search, nil when blank. With no types active
  # a search still includes folders: finding a folder by name is useful too.
  def self.for(user, exts: [], query: nil, **options)
    shape = exts.any? || query.present? ? Flat : InFolder
    shape.new(user, exts:, query:, **options)
  end

  attr_reader :user, :exts, :query, :sort, :dir

  def initialize(user, exts: [], query: nil, folder_id: nil, sort: DEFAULT_SORT, dir: DEFAULT_DIR,
                 show_hidden: false, page: nil, selected: nil)
    @user = user
    @exts = exts
    @query = query
    @folder_id = folder_id
    @sort = sort
    @dir = dir
    @show_hidden = show_hidden
    @requested_page = page
    @requested_selection = selected
  end

  # Whether dot-prefixed entries and build output are listed. Read before either shape builds its
  # scope, which is what keeps the two from answering the question differently (§14a).
  def show_hidden? = @show_hidden

  # The rows the page draws: live, and in display order.
  def nodes
    @nodes ||= arrange(page_rows.select { |node| info_by_node.key?(node.node_id) })
  end

  # The port's answer for the page's rows and for the stack members a paged folder's query left
  # out, in one call.
  def info_by_node
    @info_by_node ||= FileLayer.current.stat_all(user, node_ids: (page_rows + rows_beyond_page).map(&:node_id))
  end

  # Every node the page can draw, by id: its rows, then the members of a stack on it that the paged
  # query left out.
  def node_by_id
    @node_by_id ||= (nodes + stack_extra).index_by(&:node_id)
  end

  # What every per-row read is asked about, once per page and never per row: notes, thumbnails,
  # and the caller's addon origins.
  def shown_ids = node_by_id.keys

  # What the page draws, in order: a node id, or a Stack where its first member stood. Built after
  # the sort. A stack missing a member (vanished between reads) is drawn as its surviving files.
  def figures
    @figures ||= stacks.collapse(nodes.map(&:node_id)).flat_map do |figure|
      next [ figure ] unless figure.is_a?(Node::VersionStacks::Stack)

      live = figure.node_ids.select { |id| node_by_id.key?(id) }
      live.size == figure.size ? [ figure ] : live
    end
  end

  # The selection: a file in this listing, or nothing. A stale, foreign or off-page id is ignored,
  # since a shared link outlives its file. Checked against rows in hand, so it never names a node
  # the page does not render.
  def selected
    return @selected if defined?(@selected)

    requested = @requested_selection.presence
    @selected = (requested if requested && node_by_id[requested]&.file?)
  end

  def note_counts
    @note_counts ||= user.notes.where(node_id: shown_ids).group(:node_id).count
  end

  # `info_by_node` is passed in rather than re-stat'd: on share a second stat_all is a filesystem
  # stat per node. `backfill: true` because this page self-heals a missing thumbnail
  # (Previews::ThumbnailMap.from_info says why the polled door must not).
  def thumb_by_node
    @thumb_by_node ||= Previews::ThumbnailMap.from_info(user, shown_ids, info_by_node, backfill: true)
  end

  # Every extension the user's library holds, with its file count: { "stl" => 42, ... }. The type
  # filter offers exactly these, not the whole vocabulary. Library-wide in both shapes on purpose:
  # it is the control for choosing a whole-library view. Tallied in Ruby, since there is no portable
  # SQL for "the extension"; it is one query whatever N is (page_query_budget_test.rb). Filtered by
  # EXT_RE, so it never offers an option the filter's whitelist would ignore.
  def ext_facets
    @ext_facets ||= user.nodes.present.where(kind: "file").pluck(:name)
                        .each_with_object(Hash.new(0)) do |name, tally|
      ext = File.extname(name.to_s).downcase.delete(".")
      tally[ext] += 1 if ext.match?(FileTypeFilter::EXT_RE)
    end
  end

  private

  # Version stacks follow the account setting; the page has no switch of its own
  # (docs/invariants/files-preview.md). Read before either scope, because a paged stacked folder
  # pages its figures, which changes the query.
  def stacking? = user.stack_versions

  def stack_extra
    @stack_extra ||= rows_beyond_page.select { |node| info_by_node.key?(node.node_id) }
  end

  # Members of stacks on this page that a paged folder's query left out. One query; none without a stack.
  def rows_beyond_page
    @rows_beyond_page ||= begin
      on_page = page_rows.to_set(&:node_id)
      missing = stacks.stacks.select { |s| s.node_ids.any? { |id| on_page.include?(id) } }
                      .flat_map(&:node_ids).reject { |id| on_page.include?(id) }
      missing.empty? ? [] : user.nodes.present.where(node_id: missing).to_a
    end
  end
end
