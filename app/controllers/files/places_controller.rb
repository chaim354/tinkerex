module Files
  # The laser, CNC and design places: each a gallery of every file of its kind across the library,
  # grouped by the project whose folder holds it. What a place holds is Library::Places' answer.
  #
  # One controller for three paths, the place in the route segment and constrained to
  # Library::Places::KEYS. Its own path for the reason Files::ModelsController gives.
  #
  # Files, not a catalog: a place lists library nodes, so it has no Add menu, status chips or tags,
  # and every card opens the file's page.
  #
  # Constant in query count whatever the number of files (page_query_budget_test.rb).
  class PlacesController < ApplicationController
    # The Library's own bound, and announced the same way: a silent cut would read as "that's all
    # your laser files".
    LIMIT = Library::Listing::FLAT_LIMIT

    # `name` then `node_id` last, so the order is total and the file on the truncation boundary is
    # never the planner's choice. COALESCE because NULL sorts first on SQLite and last on Postgres
    # (§14e). LOWER so "Zebra" does not sort before "apple".
    ORDERS = {
      "recent" => "COALESCE(mtime, 0) DESC, name ASC, node_id ASC",
      "name" => "LOWER(name) ASC, name ASC, node_id ASC"
    }.freeze

    def index
      # The route constraint makes this unmissable; if a route is ever drawn without it, 404 rather
      # than NoMethodError on nil.
      @place = Library::Places.find(params[:place].to_s) or raise ActionController::RoutingError, "Not Found"

      # Every filter is a String or absent: a crafted `?q[a]=b` hash echoed into a chip's URL would 500.
      @q = (params[:q].strip.first(FilesController::QUERY_MAX).presence if params[:q].is_a?(String))
      @sort = ORDERS.key?(params[:sort]) ? params[:sort] : "recent"
      @ext = (params[:ext].downcase if params[:ext].is_a?(String) && @place.exts.include?(params[:ext].downcase))

      # `visible_entries` hides AppleDouble `._x` stubs, `*.ptr` stubs and the `.git` marker.
      everything = current_user.nodes.present.with_extension(@place.exts).visible_entries
      # Chips are what the library holds, not what the vocabulary knows: a chip for an extension the
      # user has never owned leads to an empty page. In vocabulary order, so they never jump.
      held = everything.pluck(:name).map { |name| File.extname(name).delete(".").downcase }.tally
      @ext_counts = @place.exts.filter_map { |ext| [ ext, held[ext] ] if held[ext] }.to_h

      scope = @ext ? current_user.nodes.present.with_extension([ @ext ]).visible_entries : everything
      # `ESCAPE '\'` because SQLite has no default escape character, so sanitize_sql_like alone does nothing.
      scope = scope.where("LOWER(name) LIKE ? ESCAPE '\\'", "%#{Node.sanitize_sql_like(@q.downcase)}%") if @q
      @match_count = scope.count
      @files = scope.order(Arel.sql(ORDERS.fetch(@sort))).limit(LIMIT).to_a

      # An empty page reads no folder, project or thumbnail.
      @groups = []
      return if @files.empty?

      tree = current_user.library_tree
      # "" for a file at the library root and nil for a broken chain; the card reads both as Library.
      @folders = @files.to_h { |node| [ node.node_id, tree.path_for(node.parent_node_id) ] }
      projects = current_user.projects_by_folder
      # The sort orders the projects too: recent leads with the project holding the newest file.
      order = @sort == "name" ? :name : :listed
      @groups = projects.empty? ? [ [ nil, @files ] ] : Project.group_by_folder(@files, projects:, tree:, order:, &:parent_node_id)
      # A file no renderer claims costs nothing here: the card draws the terminal badge, not a
      # spinner nothing resolves.
      @thumbs = Previews::ThumbnailMap.for(current_user, @files.map(&:node_id))
    end
  end
end
