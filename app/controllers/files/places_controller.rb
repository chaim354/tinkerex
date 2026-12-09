module Files
  # THE LASER, CNC AND DESIGN PLACES (2026-12-08): three Library views under the sidebar's Places,
  # beside 3D models. Each is a gallery of every file of its kind across the whole library, grouped
  # by the project whose folder holds it. What a place holds is Maker::FilePlaces' answer; this
  # controller lists it.
  #
  # ONE CONTROLLER, THREE PATHS (`/files/laser`, `/files/cnc`, `/files/design`), the place in the
  # route segment and constrained to Maker::FilePlaces::KEYS there. Its own path for the reason the
  # 3D models view gives (Files::ModelsController): `view` is the Library's cookie-persisted
  # list/grid toggle, and this page's `q`/`sort`/`ext` mean different things from the Library's.
  # The sidebar lights the place, not Library (ShellHelper#sidebar_current).
  #
  # FILES, NOT A CATALOG. The 3D models view lists Maker::Model rows, which a sweep creates and a
  # maker titles, tags and gives a print status. Nothing here has that layer: a place lists library
  # nodes, so it has no Add menu, no status chips and no tags, and every card opens the file's page.
  #
  # CONSTANT IN QUERY COUNT, whatever the number of files (page_query_budget_test.rb): the chips'
  # pluck, the count, the rows, and — only when there are rows — one folder tree, the projects'
  # claims and the thumbnails. The grouping and the folder names read the one tree.
  class PlacesController < ApplicationController
    # The Library's own whole-library bound (FilesController::FLAT_LIMIT), and announced the same way:
    # a silent cut would read as "that's all your laser files".
    LIMIT = FilesController::FLAT_LIMIT

    # `name` then `node_id` last in both, so the order is TOTAL and the file on the truncation
    # boundary is never the query planner's choice. COALESCE because a NULL mtime sorts first on
    # SQLite and last on Postgres (§14e). LOWER for a name sort that does not put "Zebra" before
    # "apple", as the Library's does.
    ORDERS = {
      "recent" => "COALESCE(mtime, 0) DESC, name ASC, node_id ASC",
      "name" => "LOWER(name) ASC, name ASC, node_id ASC"
    }.freeze

    def index
      # The route's constraint admits only a place's key, so this cannot miss — and if a route is
      # ever drawn without it, a 404 is the honest answer rather than a NoMethodError on nil.
      @place = Maker::FilePlaces.find(params[:place].to_s) or raise ActionController::RoutingError, "Not Found"

      # EVERY FILTER IS A STRING OR ABSENT, the 3D models view's rule: a crafted `?q[a]=b` arrives as
      # a hash, and echoed into a chip's URL it would 500.
      @q = (params[:q].strip.first(FilesController::QUERY_MAX).presence if params[:q].is_a?(String))
      @sort = ORDERS.key?(params[:sort]) ? params[:sort] : "recent"
      @ext = (params[:ext].downcase if params[:ext].is_a?(String) && @place.exts.include?(params[:ext].downcase))

      # `visible_entries`, as the Library's type view does: a macOS `._lid.lbrn2` AppleDouble stub is
      # a dot-file, and `*.ptr` stubs and the `.git` marker never show either.
      everything = current_user.nodes.present.with_extension(@place.exts).visible_entries
      # THE CHIPS ARE WHAT THE LIBRARY HOLDS, NOT WHAT THE VOCABULARY KNOWS (the Library's type
      # dropdown's rule, FilesController#ext_facets): a `.tap` chip for someone who has never owned a
      # `.tap` is a control that leads to an empty page. In the vocabulary's order, so they never jump.
      held = everything.pluck(:name).map { |name| File.extname(name).delete(".").downcase }.tally
      @ext_counts = @place.exts.filter_map { |ext| [ ext, held[ext] ] if held[ext] }.to_h

      scope = @ext ? current_user.nodes.present.with_extension([ @ext ]).visible_entries : everything
      # LOWER on both sides and `ESCAPE '\'`, the Library search's idiom (FilesController#index): on
      # SQLite there is no default escape character, so without it sanitize_sql_like does nothing.
      scope = scope.where("LOWER(name) LIKE ? ESCAPE '\\'", "%#{Node.sanitize_sql_like(@q.downcase)}%") if @q
      @match_count = scope.count
      @files = scope.order(Arel.sql(ORDERS.fetch(@sort))).limit(LIMIT).to_a

      # AN EMPTY PAGE READS NO FOLDER, NO PROJECT AND NO THUMBNAIL: the view touches none of these
      # outside the groups it loops over.
      @groups = []
      return if @files.empty?

      tree = Maker::LibraryTree.new(current_user)
      # "" for a file at the library root and nil for a broken chain; the card reads both as Library.
      @folders = @files.to_h { |node| [ node.node_id, tree.path_for(node.parent_node_id) ] }
      projects = Maker::ProjectGroups.claims(current_user)
      # THE SORT ORDERS THE PROJECTS TOO (2026-12-08): recent leads with the project holding the
      # newest file, which is where the newest-first list already puts it; name puts them A to Z.
      order = @sort == "name" ? :name : :listed
      @groups = projects.empty? ? [ [ nil, @files ] ] : Maker::ProjectGroups.by_folder(@files, projects:, tree:, order:, &:parent_node_id)
      # Every file a place holds has a renderer today (g-code included, as text), and one that did not
      # would cost nothing here: the backfill skips a file no renderer claims, and the card's thumb
      # partial, handed the name, draws the terminal badge rather than a spinner nothing resolves.
      @thumbs = Maker::Previews::ThumbnailMap.for(current_user, @files.map(&:node_id))
    end
  end
end
