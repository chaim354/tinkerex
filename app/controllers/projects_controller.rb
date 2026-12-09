# Server-rendered web UI for the Projects hub: list, create, edit, archive, and the project page
# that ties together its folder, build log, tasks, BOM and releases.
#
# Project data does not live in the file library, so an unreachable backend degrades thumbnails but
# never the page. This controller only reads file metadata; it never writes, moves or deletes bytes.
class ProjectsController < ApplicationController
  include Projects::MemberScoped
  include Projects::PublishingTab

  before_action :set_project, only: %i[show edit update destroy]

  # ?move_conflict=<id>: the prompt an attach leaves when its auto-move into this project's folder
  # hit a name collision. Shared with the file page, since an attach can come from either.
  include MoveConflicts

  # "Edit in <Addon>" on attachment tiles, the same right-click menu as the Files page.
  include AddonOrigins

  # The page's one live-node index, shared by the attachment tiles and the build-log photos.
  include PageNodes

  # "status" is only a stable base: the view re-sorts it into lifecycle order
  # (ProjectsHelper#projects_in_order). The secondary key keeps ties stable on both databases.
  SORTS = { "recent" => { updated_at: :desc }, "name" => { name: :asc },
            "status" => { status: :asc, name: :asc } }.freeze

  QUERY_MAX = 80

  # Panels absent from the normal page while empty, unless ?add=<key> opens one for this request
  # (docs/invariants/design-system.md rule 14).
  ON_DEMAND = %w[build_log tasks bom wiring releases sheets calculations].freeze

  DEMO_PUBLISH_REFUSAL = "The shared demo can't publish projects: everything made here stays " \
                         "private and is reset every night.".freeze

  # Live projects, newest activity first; `?archived=1` swaps in the archived ones. Archived is the
  # only status that decides which list a project is in; the others are badged, not filtered.
  def index
    # `== "1"`, not `.present?`: a checkbox submits "0" for off.
    @archived_view = params[:archived] == "1"
    # Applied before the archived partition, so a tag narrows both views.
    @tag = params[:tag].presence
    # The Files search idiom, so SearchController's "See all" link narrows the same way. `ESCAPE '\'`
    # is required: SQLite has no default LIKE escape, so sanitize_sql_like alone is inert there.
    @q = params[:q].to_s.strip.first(QUERY_MAX).presence
    # `presence_in` makes an unknown value read as no filter rather than an empty page.
    @kind = params[:kind].presence_in(Project::KINDS)
    scope = current_user.projects.includes(:file_attachments)
    scope = scope.tagged_with(@tag) if @tag
    scope = scope.where(kind: @kind) if @kind
    if @q
      # `projects.name`, not bare `name`: tagged_with joins tags, which has a `name` too.
      scope = scope.where("LOWER(projects.name) LIKE ? ESCAPE '\\'",
                          "%#{Project.sanitize_sql_like(@q.downcase)}%")
    end
    @sort = params[:sort].presence_in(SORTS.keys) || "recent"
    all = scope.order(SORTS.fetch(@sort)).to_a
    archived, live = all.partition { |p| p.status == "archived" }
    @projects = @archived_view ? archived : live
    @archived_count = archived.size
    @covers = Previews::ThumbnailMap.for(current_user, @projects.filter_map(&:cover_node_id))
    # Tags in use across the user's projects, for the filter chips: one query.
    @project_tags = current_user.tags.joins(:taggings)
                                .where(taggings: { taggable_type: "Project" })
                                .distinct.order(:name).pluck(:name)
    # The kinds this user has, for the chips. `other` is the column default, so a chip for it filters
    # nothing useful. Asked of all projects rather than `scope`, or filtering by one kind would leave
    # no way back.
    @project_kinds = current_user.projects.distinct.order(:kind).pluck(:kind) - [ "other" ]
  end

  def show
    # First open, for the "New" badge. `update_column` on purpose: no `updated_at` bump, because the
    # lists order by `updated_at` and merely opening a project must not reorder them.
    @project.update_column(:opened_at, Time.current) if @project.opened_at.nil?

    # Ensure the project's folder, best-effort: a port failure leaves the page rendering with no
    # folder rather than a 500. It runs before the listing, which reads the folder_node_id this
    # writes; looking at a folder must never be what mints it (docs/invariants/project-intake.md).
    # A folder in the trash answers nil on purpose; the rescue is for port failures only.
    begin
      @project.ensure_library_folder!(current_user)
    rescue StandardError
      nil
    end

    # The folder is what the page shows; @attachments stay the file-to-project relation (detach,
    # cover, the missing count). The listing never mints a folder. It must come before the panel
    # layout, because every direct subfolder is a panel.
    @listing = @project.folder_listing
    # Upload targets the project's folder; with none available the top bar asks with the chooser
    # rather than guess the root. Quiet (not primary) in the editor, whose one primary is Save
    # (design-system.md rule 13). Reads the path parameter because @editing is set further down.
    use_folder_destination(@listing.folder_id, path: @listing.path,
                           primary: request.path_parameters[:editing] != "1") if @listing.available?

    # Content blocks: one read, used for both the layout's pairs and the index the partials render
    # from, so a block created between two reads can never reach the loop as a key with no kind.
    @blocks = @project.blocks.to_a
    @blocks_by_key = @blocks.index_by(&:layout_key)
    @panel_layout = @project.panel_layout(folders: @listing.panel_folders,
                                          blocks: @blocks.map { |b| [ b.key, b.kind ] },
                                          root_repo: @listing.root_repo?)
    # What the chooser calls each panel: the fixed labels, each folder's own name, and each block's
    # label (its kind plus its heading, so two blocks can be told apart). Built from the walk, never
    # `tree`: no row may load before #shown! below.
    @panel_labels = Project::PANEL_LABELS.merge(
      @listing.panel_folder_names.to_h { |id, name| [ Project::Kind.folder_key(id), name ] }
    ).merge(@blocks.to_h { |b| [ b.layout_key, helpers.block_label(b) ] })

    # Edit mode turns on chrome only; every load below is the same. `path_parameters`, not `params`:
    # it arrives only as a route default, so `?editing=1` on the plain URL cannot switch it on.
    @editing = request.path_parameters[:editing] == "1"
    # One panel rendered in a view the draft chose but has not saved, overridden in memory only.
    # Anything other than a panel offering that view is a 404: the only client is our own controller.
    if @editing && params[:panel].present?
      # The key that reaches `render` is the layout's own element, never the parameter's string, so
      # the partial name comes from the model (and Brakeman's dynamic-render check agrees).
      asked = params[:panel].to_s
      @panel_key = @panel_layout.order.find { |k| k == asked }
      wanted = params[:view].to_s
      raise ActiveRecord::RecordNotFound unless @panel_key && Project::Kind.offered_views(@panel_key).include?(wanted)

      @panel_layout = @panel_layout.with(views: @panel_layout.views.merge(@panel_key => wanted))
    end
    # Set here because projects/_view_toggle reads it.
    @switched_panel = switched_panel

    # Each panel's open folder (`?at[<panel id>]=<node id>`), placed off the listing's walk. Then the
    # folders on screen are declared to the listing (#shown!), so only their files share the tile
    # cap. Everything above reads the walk only, never rows: #shown! refuses a late call.
    @panel_paths = panel_paths
    @panel_at = @panel_paths.transform_values(&:last)
    untiled = untiled_panel_ids
    @shown_dir_ids = (@listing.panel_folder_names.keys - untiled).map { |id| @panel_paths.fetch(id, [ id ]).last }
    @listing.shown!(@shown_dir_ids)

    # The Files panel's "Recently changed" row. After the layout and edit flag, because it leaves out
    # panels that draw no file cells: a hidden panel takes its files off the page. Decided per panel,
    # never per open folder.
    no_tiles = dirs_without_tiles(untiled)
    @recent_files = @listing.recent_files(skip: no_tiles)

    # A file deleted from the library leaves the project page immediately; FileAttachment::Reaper
    # destroys the row only after the undo window, because a tombstone can return with the same
    # node_id and the attachment is keyed on it (CLAUDE.md §14d). `.present` is what makes a missing
    # key mean "tombstoned or gone". One index and one ThumbnailMap over the page's whole union
    # (PageNodes); ThumbnailMap::BACKFILL_LIMIT is per call, so one call is one budget.
    all_attachments = @project.file_attachments.order(:position).to_a
    # :rich_text_body avoids a query per entry (page_query_budget_test.rb). Loaded above the index,
    # because its photos are part of the union.
    @entries = @project.build_log_entries
                       .includes(:file_attachments, :rich_text_body)
                       .reorder(logged_at: :desc).to_a
    entry_photo_ids = @entries.flat_map { |e| e.file_attachments.map(&:node_id) }
    # The BOM panel, loaded above the union so a file line's target joins it. @bom_lines_shown is
    # sliced in Ruby, so the rollup and the cap agree about which lines exist. Skipped when hidden:
    # only the BOM panel reads these. (@tasks, @sheets and @entries cannot be skipped: the stats
    # line and the Photos panel read them.)
    bom_shown = @panel_layout.visible?("bom")
    @bom = bom_shown ? @project.current_bom : nil
    @bom_lines = @bom ? @bom.lines.includes(:inventory_item, :supplier).to_a : []
    @bom_lines_shown = @bom_lines.first(Projects::BomLinesController::PANEL_CAP)
    @bom_rollup = Bom::Rollup.new(@bom_lines)
    @items = bom_shown ? current_user.inventory_items.order(:name).pluck(:name, :id) : []
    @suppliers = bom_shown ? current_user.suppliers.order(:name).pluck(:name, :id) : []
    # The cover and image blocks' pictures join the union, so a tombstoned one renders nothing
    # rather than a poll cell that spins forever. A chosen cover is an unvalidated column.
    cover_id = @project.cover_node_id
    @page_nodes = live_nodes_for(all_attachments.map(&:node_id) + entry_photo_ids +
                                 @bom_lines.filter_map(&:node_id) + @blocks.filter_map(&:node_id) +
                                 [ cover_id ].compact)
    @cover_node = cover_id && @page_nodes[cover_id]
    @attachments, missing = all_attachments.partition { |a| @page_nodes.key?(a.node_id) }
    # Not silent: the panel says how many left and points at the Trash.
    @missing_attachment_count = missing.size
    # One repository card per repo Dir in the folder's tree, keyed by node_id. RepoCard needs the full
    # Dir (its files and children), which @listing.repos flattens away.
    #
    # The repo dirs' own nodes come from one batched query, never one per repo: the number of
    # repositories grows with N (page_query_budget_test.rb). The folder's own node rides the same query.
    repo_dirs = collect_repo_dirs(@listing.tree)
    repo_roots = current_user.nodes.present
                             .where(node_id: repo_dirs.map(&:node_id) + [ @listing.folder_id ].compact, kind: "dir")
                             .index_by(&:node_id)
    @repo_cards = repo_dirs.index_by(&:node_id).transform_values do |dir|
      RepoCard.for(user: current_user, dir:, root_node: repo_roots[dir.node_id],
                          listing: @listing, capabilities:)
    end
    # The root's own card, for a project whose folder is itself a working tree: a synthetic Dir of
    # the loose rows and the tree. Git facts only; the README is its own panel on every project.
    @root_card = nil
    @readme_source = nil
    # The README is a port read (a WAN one on chunk_remote), so only when its panel shows. Read here,
    # rendered below after the thumbnail query, so its image regions join that one query.
    readme_shown = @panel_layout.visible?("readme")
    if @listing.available?
      if @listing.root_repo?
        root_dir = Project::FolderListing::Dir.new(node_id: @listing.folder_id, name: @project.name,
                                                        path: @listing.path, repo?: true,
                                                        children: @listing.tree, files: @listing.loose)
        # `readme: false`: the root card keeps its git facts; the README is the panel's.
        @root_card = RepoCard.for(user: current_user, dir: root_dir, root_node: repo_roots[@listing.folder_id],
                                         listing: @listing, capabilities:, readme: false)
      end
      @readme_source = Readme.source(user: current_user, rows: @listing.loose) if readme_shown
    end
    # The README the editor edits. Readme.row_in is the one preference order, so the panel that
    # shows a README and the door that saves it agree on which file. True with no README at all
    # ("Write a README"). The size cap is FilesController's constant, never a second copy.
    @readme_row = @listing.available? ? Readme.row_in(@listing.loose) : nil
    @readme_editable = @listing.available? &&
                       (@readme_row.nil? || @readme_row.node.size.to_i <= FilesController::EDITABLE_MAX_BYTES)
    # Releases, skipped when hidden: a port round trip and a git tag read per repository.
    # `includes` avoids a query per release (page_query_budget_test.rb).
    releases_shown = @panel_layout.visible?("releases")
    @releases = releases_shown ? @project.releases.includes(:files, :rich_text_notes).to_a : []
    # One `stat_all` over every released file, never one `stat` per file. An absent key means the
    # node is no longer live, which the panel shows as "no longer in the library".
    release_node_ids = @releases.flat_map { |r| r.files.map(&:node_id) }.uniq
    @release_tokens = release_node_ids.empty? ? {} : FileLayer.current.stat_all(current_user, node_ids: release_node_ids)
    # The tag picker reads tags only where the library is a local folder, asked of the capability,
    # never an adapter class (docs/invariants/git-editing.md). Elsewhere the tag is free text.
    @release_repos = releases_shown && capabilities.local_worktree? ? release_repo_tags(repo_dirs, repo_roots) : []
    @project_models = if @panel_layout.visible?("models")
      @project.models_panel(attached_node_ids: @attachments.map(&:node_id))
    end
    # The thumbnail union is exactly what this render paints, one term per painting surface.
    # ThumbnailMap.for backfills (creates a preview row and enqueues a render) for every id it is
    # handed, from a bounded budget: an id nothing paints wastes that budget, and a painted id the
    # union misses spins and ends as a badge. Tiles are the loose files, each shown folder's own
    # files, and the backups drawn beside them; a file in a folder nobody opened draws no tile.
    load_version_stacks(no_tiles)
    on_screen = @shown_dir_ids.to_set.add(@listing.folder_id)
    tile_ids = @listing.loose.map(&:node_id) +
               @listing.backups.select { |row| !@stacks.stacked?(row.node_id) || on_screen.include?(row.node.parent_node_id) }
                       .map(&:node_id) +
               @shown_dir_ids.flat_map { |id| @listing.dir(id)&.files&.map(&:node_id) || [] }
    # Photos paints every image in the folder at any depth, so it is its own term in the union.
    @photo_rows = Project::Photos.rows(listing: @listing, entries: @entries, page_nodes: @page_nodes)
    # The editor's image and cover pickers draw the folder's images, already in @photo_rows' union term.
    @folder_images = @editing ? @listing.all_rows.select { |row| row.role == "image" } : []
    @folder_files = @editing ? @listing.folder_file_paths : {}
    # Only live block pictures: a dead id would spend a backfill slot on a block that renders nothing.
    block_thumb_ids = @blocks.select { |b| b.kind == "image" }.filter_map(&:node_id).select { |id| @page_nodes.key?(id) }
    # The recent row goes first in the union, because BACKFILL_LIMIT is spent in order and this row
    # tops the Files panel; a recent file past FILE_CAP is not in `tile_ids`. Model covers second.
    recent_ids = @recent_files.map(&:node_id)
    model_cover_ids = @project_models ? @project_models.models.filter_map(&:cover_node_id) : []
    @page_thumbs = Previews::ThumbnailMap.for(
      current_user, recent_ids + model_cover_ids + tile_ids + @photo_rows.map(&:node_id) + block_thumb_ids +
                    Array(@readme_source&.image_node_ids) + (@cover_node ? [ cover_id ] : [])
    )
    # Tiles only, not photo rows: only tiles carry the right-click menu that reads an origin.
    @addon_origins = addon_origins_for((recent_ids + tile_ids).uniq)
    @tasks = @project.tasks.order(:position, :created_at).to_a
    @sheets = @project.sheets.to_a
    # Rendered after @page_thumbs and @tasks, which its live regions read. `bom_lines` is nil when
    # the BOM panel is hidden, so a `bom` region loads the lines itself.
    @readme = if @readme_source
      context = Readme::Live::Context.new(user: current_user, project: @project, listing: @listing,
                                                 bom_lines: (bom_shown ? @bom_lines : nil), tasks: @tasks,
                                                 entries: @entries, thumbs: @page_thumbs)
      Readme.render(@readme_source, base_path: @listing.path, index: @listing.path_index,
                           link: RepoCard::DEFAULT_LINK,
                           image_link: helpers.maker_image_link(@listing, @page_thumbs), context:)
    end
    # Wiring and calculations are skipped when hidden: their panels are their only readers.
    @connections = @panel_layout.visible?("wiring") ? @project.connections.to_a : []
    @calculations = @panel_layout.visible?("calculations") ? @project.calculations.to_a : []
    # A real object, because Action Text's rich_text_area reads its value from the form's object.
    @new_entry = @project.build_log_entries.new
    @move_conflict = move_conflict_prompt
    # A one-shot render hint from Projects::ScansController, in the URL rather than the session so
    # the reload drops it.
    @scan_started = params[:scanning] == "1"
    # Which on-demand panels leave the page, decided here and never in Project::Kind.layout_for: the
    # layout is shared with the public page, its feed, bundle and BOM CSV, which treat empty panels
    # their own way. Last, because every panel's data is loaded by now. A panel the maker hid stays
    # hidden; ?add= opens one visible on-demand panel for this request and writes nothing. The editor
    # shows every panel, so none of this runs there.
    unless @editing
      requested = params[:add] if params[:add].is_a?(String)
      @add_panel = requested if ON_DEMAND.include?(requested) && @panel_layout.visible?(requested)
      @absent_panels = ON_DEMAND.select do |key|
        @panel_layout.visible?(key) && key != @add_panel && !panel_has_rows?(key)
      end
      # "Also in this project": hidden panels that hold rows (design-system.md rule 14).
      @hidden_rows = @project.hidden_rows(layout: @panel_layout, sheets: @sheets)
    end
    if @panel_key
      render partial: "projects/panel_body", locals: { key: @panel_key, extra: {} }, layout: false
    elsif @switched_panel
      render turbo_stream: switched_panel_streams
    elsif (@frame_key = frame_panel_key)
      # A template, not a partial, so it renders in layouts/turbo_rails/frame, whose real <head>
      # lets Turbo record the promoted visit; otherwise Back shows the wrong folder.
      render :panel_frame
    end
  end

  def new
    @project = current_user.projects.new(status: "planning")
  end

  def create
    @project = current_user.projects.new(project_params)
    result = @project.save_with_folder if demo_may_publish?(@project)
    if result&.created?
      redirect_to project_path(@project), notice: result.notice, alert: result.alert
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit; end

  # Assign, then ask, then save, so the demo's refusal sees the state the save would leave.
  def update
    @project.assign_attributes(project_params)
    # The Publishing tab posts here too, and both outcomes return to it. `return_to` is a literal
    # flag resolved to this project's own tab, never a URL, so there is no open redirect (§14d).
    # A refusal re-renders the tab with what was typed, 422 so Turbo renders it in place.
    from_publishing = params[:return_to] == "publishing"
    if demo_may_publish?(@project) && @project.save
      redirect_to (from_publishing ? publishing_project_path(@project) : project_path(@project)), notice: publish_notice
    elsif from_publishing
      load_publishing
      render "projects/publishings/show", status: :unprocessable_entity
    else
      render :edit, status: :unprocessable_entity
    end
  end

  # Soft archive: keeps the record and its history.
  #
  # "Not a project" and "Archive" are one write with two sentences. Archiving is the dismissal: an
  # archived project keeps folder_node_id, so discovery never offers its folder again
  # (docs/invariants/project-intake.md). `dismiss` changes the flash and nothing else, so the
  # write cannot drift between two doors.
  def destroy
    dismissing = params[:dismiss] == "1"
    @project.archive!
    notice = if dismissing
      "“#{@project.name}” is not a project. Its folder stays in your library, and the app " \
      "won't adopt it again."
    else
      "Archived #{@project.name}."
    end
    redirect_to projects_path, notice:
  end

  private

  # The shared demo publishes nothing (Tinkerex::Demo). Refused on create and update through the
  # validation-error branch, so each form shows it like any other refusal. It asks about the state
  # the save would leave, so saving a demo project private always works.
  def demo_may_publish?(project)
    return true unless project.published? && Tinkerex::Demo.demo?(current_user)

    project.errors.add(:base, DEMO_PUBLISH_REFUSAL)
    false
  end

  # Whether an on-demand panel holds a row, read from what #show loaded (no query). A hidden panel's
  # ivar is [], never nil. An empty BOM revision is no row: its lines are the rows.
  def panel_has_rows?(key)
    case key
    when "build_log" then @entries.any?
    when "tasks" then @tasks.any?
    when "bom" then @bom_lines.any?
    when "wiring" then @connections.any?
    when "releases" then @releases.any?
    when "sheets" then @sheets.any?
    when "calculations" then @calculations.any?
    end
  end

  # One Node::VersionStacks result over every file a stacking panel draws, in one query. Every
  # folder beneath a stacking panel goes in, opened or not, so a folder opened with `?at=` finds its
  # stacks made; other panels' rows answer "not stacked".
  #
  # In a stacking panel a backup of a file beside it joins that file's stack instead of the Backups
  # group; one that stacks with nothing stays in Backups. @stacked_backups says which, per folder.
  def load_version_stacks(no_tiles)
    skipped = no_tiles.flat_map(&:subtree_dir_ids).to_set
    owner = {}
    @listing.tree.each do |dir|
      key = Project::Kind.folder_key(dir.node_id)
      next if skipped.include?(dir.node_id) || !@panel_layout.stacked?(key)

      stacking_dirs(dir, skipped).each { |id| owner[id] = key }
    end
    owner[@listing.folder_id] = "attachments" if @listing.folder_id && @panel_layout.stacked?("attachments")
    rows = @listing.all_rows.select { |row| owner.key?(row.node.parent_node_id) }
                   .reject { |row| row.node_id == @readme_row&.node_id }
    @stacks = Node::VersionStacks.for_records(current_user, rows.map(&:node))
    @stacked_backups = @listing.backups.select { |row| @stacks.stacked?(row.node_id) }
                               .group_by { |row| row.node.parent_node_id }
  end

  # A folder panel's dir and every dir beneath it, less any `skipped`.
  def stacking_dirs(dir, skipped)
    [ dir.node_id ] + dir.children.reject { |child| skipped.include?(child.node_id) }.flat_map { |child| stacking_dirs(child, skipped) }
  end

  # Every repo? Dir at any depth, as full Dirs: RepoCard needs a repo's own files to find its README,
  # which @listing.repos discards.
  def collect_repo_dirs(dirs)
    dirs.flat_map { |d| (d.repo? ? [ d ] : []) + collect_repo_dirs(d.children) }
  end

  # { panel folder id => [dir ids from the panel's folder down to the open one] }, for each panel
  # whose `at` names a folder beneath it in the walk. Anything else (stale, foreign, a file, a
  # non-String) leaves the panel at its own folder, never a 404. The editor opens none.
  def panel_paths
    raw = params[:at]
    return {} if @editing || !raw.is_a?(ActionController::Parameters)

    wanted = raw.to_unsafe_h
    @listing.panel_folder_names.keys.each_with_object({}) do |panel_id, out|
      target = wanted[panel_id]
      path = target.is_a?(String) && @listing.walk_path(panel_id, target)
      out[panel_id] = path if path && path.size > 1
    end
  end

  # The depth-one panels this render draws no file cells for, as node ids off the walk (#shown!
  # needs them before rows load): a folder panel the maker hid (except in the editor, which draws
  # hidden panels ghosted with their tiles), and a panel in the browser view. The panel's view
  # decides, never `repo?` alone, and it is decided per panel, never per open folder.
  def untiled_panel_ids
    @listing.panel_folder_names.keys.select do |id|
      key = Project::Kind.folder_key(id)
      (!@editing && !@panel_layout.visible?(key)) || @panel_layout.view_for(key) == "browser"
    end
  end

  # The folder panel a Turbo Frame request names (a folder tile or path-bar link), or nil for the
  # whole page. The header is matched against each panel's frame id, so the key that reaches
  # `render` is the layout's own element. The editor never gets one.
  def frame_panel_key
    id = turbo_frame_request_id
    return if @editing || id.blank?

    @panel_layout.visible.find { |k| @panel_layout.folder?(k) && helpers.panel_frame_id(k) == id }
  end

  # The Dirs #untiled_panel_ids named, so the recent query can subtract them before its LIMIT and
  # the version stacks can skip their subtrees.
  def dirs_without_tiles(ids)
    wanted = ids.to_set
    walk = ->(dirs) { dirs.flat_map { |d| (wanted.include?(d.node_id) ? [ d ] : []) + walk.(d.children) } }
    walk.(@listing.tree)
  end

  # The panel a view button just switched, or nil for the whole page. Projects::PanelsController
  # redirects here with `panel=<key>`, and Turbo follows with the form's Accept header. All three
  # must hold, and failing any is the page, never an error:
  #   * the request takes a stream (no JavaScript gets the page);
  #   * the key is visible and offers views (Turbo sends that Accept on every form's redirect here,
  #     and a stream naming a section the page lacks would silently change nothing);
  #   * not the editor, whose own `panel` means a draft's view.
  # `find` over the visible keys returns the layout's own string, never the parameter's.
  def switched_panel
    return if @editing || !request.accepts.include?(Mime[:turbo_stream])

    key = @panel_layout.visible.find { |k| k == params[:panel] }
    key if key && Project::Kind.offered_views(key).any?
  end

  # The switched panel, replaced by id: the Files panel by its layout key, a folder panel by its
  # Turbo Frame id (replacing the inner section would nest a frame in the frame). Nothing else in the
  # document changes. With `files=1` the Files panel comes too, since its recent row depends on which
  # folders are in the browser view; it goes second, because Turbo focuses the first marked element
  # and that must be the pressed button.
  def switched_panel_streams
    keys = [ @switched_panel ]
    keys << "attachments" if params[:files] == "1" && @panel_layout.folder?(@switched_panel)
    keys.map do |key|
      target = @panel_layout.folder?(key) ? helpers.panel_frame_id(key) : key
      turbo_stream.replace(target, partial: "projects/panel_body", locals: { key: key, extra: {} })
    end
  end

  # [[dir name, dir node_id, [tag names]]] for the release composer's picker, over what #show already
  # collected. A repository with no tags is dropped.
  #
  # Rescued per repository, so one unreadable working tree costs only its own tags. `refusal` is
  # asked before anything reads the repository: a locked repository is refused, not opened
  # (docs/invariants/git-editing.md).
  def release_repo_tags(dirs, roots)
    dirs.filter_map do |dir|
      root = roots[dir.node_id]
      next if root.nil?

      tags = begin
        local = Git::LocalRepo.open(current_user, root)
        local.refusal ? [] : local.tags.map(&:name)
      rescue StandardError => e
        Rails.logger.warn("[releases] tags unreadable for #{dir.name}: #{e.class} #{e.message}")
        []
      end
      tags.any? ? [ dir.name, dir.node_id, tags ] : nil
    end
  end

  # `cover_clear` is not a column, so it is read here rather than permitted (permitting it would
  # raise on update). Clearing wins over choosing, by the order of the two lines.
  #
  # `cover_node_id` is not validated against a live node on purpose: every surface that renders a
  # cover looks it up through current_user, so a foreign id resolves to nothing, not a leak.
  def project_params
    attrs = params.require(:project).permit(:name, :description, :status, :cover_node_id, :tag_list,
                                            :visibility, :license, :autofile, :kind, :stack_versions)
    attrs[:cover_node_id] = nil if params[:project][:cover_clear] == "1"
    # "Use my default" is blank and must store NULL, never false: NULL follows the owner's setting
    # (Project#stacking?).
    attrs[:stack_versions] = attrs[:stack_versions].presence if attrs.key?(:stack_versions)
    # Archiving is #destroy's button, with its own sentence; a hand-posted `archived` from the edit
    # form is stripped. The other statuses are legitimate.
    attrs.delete(:status) if attrs[:status] == "archived"
    attrs
  end

  # What a visibility change did, in the maker's terms: publishing makes every file in the folder
  # and every attached file downloadable, and a maker cannot consent to what nobody told them.
  # `saved_change_to_visibility?`, not `published?`, so renaming does not re-announce a publication.
  def publish_notice
    return "Saved #{@project.name}." unless @project.saved_change_to_visibility?
    return "#{@project.name} is private again. Its public page is gone." unless @project.published?

    url = public_project_url(@project.user.handle, @project.slug,
                             **(@project.unlisted? ? { k: @project.unlisted_token } : {}))
    who = @project.unlisted? ? "anyone with that link" : "anyone"
    "Published at #{url}. Everything in the project's folder, and every file attached to it, is now downloadable by #{who}."
  end
end
