# One search over everything the web app shows. Each kind is one capped query plus one count, in
# the Files idiom: `LOWER(col) LIKE ? ESCAPE '\'` with `sanitize_sql_like`. The ESCAPE clause is
# required: SQLite has no default escape character, so without it the sanitizing does nothing.
#
# Every scope reads off `current_user`, never a bare model class (§8).
class SearchController < ApplicationController
  # Same bound as FilesController::QUERY_MAX: it bounds the LIKE pattern.
  QUERY_MAX = 80
  # Per kind on the results page; each group's "See all" shows the rest.
  PER_GROUP = 5
  # The Files group's stacks are built among the first STACK_SCAN matches by name. A stack's members
  # share a folder and a name, so they sort together; past the bound each file counts as one figure.
  STACK_SCAN = Library::Listing::FLAT_LIMIT

  # A Files-group row standing for a version stack: the stack, and its latest member's node, which
  # the row links to. `id` is the node's, as a file row's is (the `folders` map is keyed by it).
  StackHit = Data.define(:stack, :node) do
    def id = node.id
  end

  def index
    # The account's setting, the same answer the Library gives; this page has no switch.
    @stacking = current_user.stack_versions
    @q = params[:q].to_s.strip.first(QUERY_MAX)
    @groups = []
    return if @q.blank?

    like = "%#{Node.sanitize_sql_like(@q.downcase)}%"

    # Files: live, and filtered exactly like a folder view with hidden files off.
    files = current_user.nodes.present.where(kind: "file")
                        .visible_entries(false)
                        .where("LOWER(name) LIKE ? ESCAPE '\\'", like)
    # Each row names its folder, so same-named files can be told apart.
    group = @stacking ? add_stacked_files(files) : add_group("Files", :file, files.order(:name), files_path(q: @q))
    group[:folders] = folders_for(group[:records].to_h { |rec| [ rec.id, (rec.respond_to?(:stack) ? rec.node : rec).parent_node_id ] }) if group

    # Folders, matched by name, never by `storage_path`: chunk_remote never writes that column, so a
    # LIKE over it would be empty there, one condition with two answers across backends (§14a).
    # Inherited limitation: `.git` is hidden by name, so on chunk_remote a directory inside `.git`
    # can still match by its own name.
    folders = current_user.nodes.present.where(kind: "dir")
                          .visible_entries(false)
                          .where("LOWER(name) LIKE ? ESCAPE '\\'", like)
    # No "See all": the Files index has no folder-only listing.
    if (group = add_group("Folders", :folder, folders.order(:name), nil))
      group[:folders] = folders_for(group[:records].to_h { |node| [ node.id, node.parent_node_id ] })
    end

    # Projects: name only, archived included (only the projects index hides them). Not the
    # description, which the web no longer shows (the README is the description, 2026-12-11), and
    # never the README, which lives behind the port: a port read per row is what §2 forbids.
    projects = current_user.projects.where("LOWER(name) LIKE ? ESCAPE '\\'", like)
    add_group("Projects", :project, projects.order(:name), projects_path(q: @q))

    # Models: title only. `catalogued` excludes a dismissed auto model, as the 3D models view does.
    # Where a model sits is Model.placements' answer, the same its card gives.
    models = current_user.models.catalogued.where("LOWER(title) LIKE ? ESCAPE '\\'", like)
    if (group = add_group("3D models", :model, models.order(:title), files_models_path(q: @q)))
      group[:folders] = folders_for(Model.placements(current_user, group[:records], tree: library_tree))
    end

    # Notes: the body, through the association `has_rich_text :body` declares, never a hand-written
    # join that could drift from it. Only notes on a live file, since each row links to that file.
    #
    # README text is deliberately not searched: it is read through the port per project, which a
    # search page with a constant query budget cannot afford. It needs a stored index.
    notes = current_user.notes
                        .joins(:rich_text_body)
                        .where(node_id: current_user.nodes.present.select(:node_id))
                        # Matches the stored HTML, not the text, so a tag name or href can match.
                        .where("LOWER(action_text_rich_texts.body) LIKE ? ESCAPE '\\'", like)
                        .includes(:rich_text_body)
                        .order(created_at: :desc)
    if (group = add_group("Notes", :note, notes, nil))
      # File names for the capped rows only, as a second query: a `select` on the scope would break
      # add_group's `.count`.
      group[:node_names] = current_user.nodes.where(node_id: group[:records].map(&:node_id))
                                       .pluck(:node_id, :name).to_h
    end

    # Inventory: name or part number, mirroring InventoryItemsController#index.
    items = current_user.inventory_items.includes(:location)
                        .where("LOWER(name) LIKE ? ESCAPE '\\' OR LOWER(part_number) LIKE ? ESCAPE '\\'",
                               like, like)
    add_group("Inventory", :inventory_item, items.order(:name), inventory_items_path(q: @q))

    # Tags: no LOWER() needed, because Tag downcases `name` on write. No "See all": there is no tag
    # index page.
    tags = current_user.tags.where("name LIKE ? ESCAPE '\\'", like)
    add_group("Tags", :tag, tags.order(:name), nil)
  end

  private

  # The folder each rendered row sits in, from `{ record id => folder id }`. One Library::Tree for
  # the page, so every group shares one pluck (page_query_budget_test.rb).
  def folders_for(folder_ids) = helpers.result_folders(folder_ids, tree: library_tree)

  def library_tree = @library_tree ||= current_user.library_tree

  # The Files group with versions stacked: one row per stack, linking its latest member. `total`
  # counts figures and `files` the files they stand for. Five queries whatever the number of matches.
  def add_stacked_files(files)
    matched = files.count
    return if matched.zero?

    ids = files.order(:name).limit(STACK_SCAN).pluck(:node_id)
    stacks = Node::VersionStacks.for_nodes(current_user, ids)
    figures = stacks.collapse(ids)
    shown = figures.first(PER_GROUP)
    nodes = current_user.nodes.where(node_id: shown.map { |f| f.is_a?(Node::VersionStacks::Stack) ? f.latest.node_id : f })
                        .index_by(&:node_id)
    records = shown.filter_map do |f|
      f.is_a?(Node::VersionStacks::Stack) ? (nodes[f.latest.node_id] && StackHit.new(stack: f, node: nodes[f.latest.node_id])) : nodes[f]
    end
    group = { title: "Files", kind: :file, records:, total: figures.size + (matched - ids.size), files: matched,
              more_path: files_path(q: @q) }
    @groups << group
    group
  end

  # Adds a group and returns it, or nil (and adds nothing) when there are no matches, so the view
  # never renders an empty group. `total` is one unbounded count per kind. The scope must carry no
  # `select` values: `.count` on one builds `COUNT(a, b)`, which is not SQL.
  def add_group(title, kind, scope, more_path)
    total = scope.count
    return if total.zero?

    group = { title:, kind:, records: scope.limit(PER_GROUP).to_a, total:, more_path: }
    @groups << group
    group
  end
end
