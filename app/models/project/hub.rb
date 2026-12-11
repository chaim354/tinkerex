# Everything the maker's own project page shows ("the hub", docs/invariants/design-system.md),
# loaded once per request. ProjectsController#show builds one and its templates read it; what only
# the request can say (the editor flag, which panel a frame or a stream names) stays in the
# controller. Project::Publication is the same idea for the public page.
#
# Every reader is memoised and loads on first use, so a reader's order is its dependencies. Three
# things here are rules, not arrangements:
#
#   * NO ROW OF THE FOLDER LOADS BEFORE THE FOLDERS ON SCREEN ARE DECLARED. #listing calls
#     FolderListing#shown! first, so only those folders' files share the tile cap. Everything that
#     decides which folders show (the layout, the open folders) reads `walk`, which loads no row,
#     and #shown! raises on a late call, so a mistake here is loud.
#   * A HIDDEN PANEL'S ROWS ARE NOT LOADED. Each panel-only reader asks the layout first and answers
#     empty, which is also what lets the editor draw a hidden panel as a quiet ghost.
#   * EVERY THUMBNAIL THE PAGE PAINTS COMES FROM ONE ThumbnailMap CALL (#page_thumbs), because its
#     backfill budget is per call.
class Project::Hub
  # Panels absent from the normal page while empty, unless `add` opens one for this request
  # (docs/invariants/design-system.md rule 14).
  ON_DEMAND = %w[build_log tasks bom wiring releases sheets calculations].freeze

  # How many BOM lines the panel draws; the rest are on the BOM's own page.
  BOM_PANEL_CAP = 8

  attr_reader :project, :user

  # `at` is { panel folder id => the folder open in it }, as the URL gave it. `add` names an
  # on-demand panel to open for this request. `draft` is [panel key, view]: one panel in a view the
  # editor has chosen and not saved.
  def initialize(project, editing: false, at: nil, add: nil, draft: nil)
    @project = project
    @user = project.user
    @editing = editing
    @at = at.is_a?(Hash) ? at : {}
    @add = add
    @draft = draft
  end

  # Edit mode turns on chrome only; every load is the same, except that the editor opens no folder
  # and hides no empty panel.
  def editing? = @editing

  # The folder is what the page shows; #attachments stay the file-to-project relation (detach,
  # cover, the missing count). Building this never mints a folder.
  def listing = @listing ||= walk.shown!(shown_dir_ids)

  # Content blocks: one read, used for both the layout's pairs and the index the partials render
  # from, so a block created between two reads can never reach the loop as a key with no kind.
  def blocks = @blocks ||= project.blocks.to_a

  def blocks_by_key = @blocks_by_key ||= blocks.index_by(&:layout_key)

  # The saved layout, with a draft's view laid over it in memory only.
  def panel_layout
    @panel_layout ||= if draft_panel
      saved_layout.with(views: saved_layout.views.merge(draft_panel => @draft.last))
    else
      saved_layout
    end
  end

  # The panel a draft names, or nil with no draft. It is the layout's own element, never the
  # caller's string, so a partial name always comes from the model. Anything other than a panel
  # offering that view is not found: the only client is the editor's own script.
  def draft_panel
    return @draft_panel if defined?(@draft_panel)

    @draft_panel = @draft && begin
      asked, wanted = @draft
      key = saved_layout.order.find { |k| k == asked }
      raise ActiveRecord::RecordNotFound unless key && Project::Kind.offered_views(key).include?(wanted)

      key
    end
  end

  # What the chooser calls each panel: the fixed labels, each folder's own name, and each block's
  # label (its kind plus its heading, so two blocks can be told apart).
  def panel_labels
    @panel_labels ||= Project::PANEL_LABELS.merge(
      walk.panel_folder_names.to_h { |id, name| [ Project::Kind.folder_key(id), name ] }
    ).merge(blocks.to_h { |b| [ b.layout_key, b.label ] })
  end

  # { panel folder id => [dir ids from the panel's folder down to the open one] }, for each panel
  # whose `at` names a folder beneath it in the walk. Anything else (stale, foreign, a file, not a
  # String) leaves the panel at its own folder, never a 404. The editor opens none.
  def panel_paths
    @panel_paths ||= if editing?
      {}
    else
      walk.panel_folder_names.keys.each_with_object({}) do |panel_id, out|
        target = @at[panel_id]
        path = target.is_a?(String) && walk.walk_path(panel_id, target)
        out[panel_id] = path if path && path.size > 1
      end
    end
  end

  # Each panel's open folder.
  def panel_at = @panel_at ||= panel_paths.transform_values(&:last)

  # The Files panel's "Recently changed" row. It leaves out panels that draw no file cells: a hidden
  # panel takes its files off the page. Decided per panel, never per open folder.
  def recent_files = @recent_files ||= listing.recent_files(skip: dirs_without_tiles)

  # :rich_text_body avoids a query per entry (page_query_budget_test.rb). Never skipped: the stats
  # line and the Photos panel read these whatever the Build log panel does.
  def entries
    @entries ||= project.build_log_entries.includes(:file_attachments, :rich_text_body)
                        .reorder(logged_at: :desc).to_a
  end

  # The BOM panel. #bom_lines_shown is sliced in Ruby, so the rollup and the cap agree about which
  # lines exist.
  def bom
    return @bom if defined?(@bom)

    @bom = panel_layout.visible?("bom") ? project.current_bom : nil
  end

  def bom_lines = @bom_lines ||= bom ? bom.lines.includes(:inventory_item, :supplier).to_a : []

  def bom_lines_shown = bom_lines.first(BOM_PANEL_CAP)

  def bom_rollup = @bom_rollup ||= Bom::Rollup.new(bom_lines)

  # The BOM composer's choices, [name, id] pairs.
  def items
    @items ||= panel_layout.visible?("bom") ? user.inventory_items.order(:name).pluck(:name, :id) : []
  end

  def suppliers
    @suppliers ||= panel_layout.visible?("bom") ? user.suppliers.order(:name).pluck(:name, :id) : []
  end

  # The page's one live-node index: every node an attachment, a build-log photo, a BOM file line, a
  # block or the cover names, in one query. A missing key means "tombstoned or gone", so a dead
  # picture renders nothing where a poll cell would spin forever. A chosen cover is an unvalidated
  # column, which is why it is in the union.
  def page_nodes
    @page_nodes ||= user.live_nodes(
      all_attachments.map(&:node_id) + entries.flat_map { |e| e.file_attachments.map(&:node_id) } +
      bom_lines.filter_map(&:node_id) + blocks.filter_map(&:node_id) + [ project.cover_node_id ].compact
    )
  end

  def cover_node
    id = project.cover_node_id
    id && page_nodes[id]
  end

  # A file deleted from the library leaves the page at once; FileAttachment::Reaper destroys the
  # row only after the undo window, because a tombstone can return with the same node_id and the
  # attachment is keyed on it (CLAUDE.md §14d).
  def attachments = live_and_missing_attachments.first

  # Not silent: the panel says how many left and points at the Trash.
  def missing_attachment_count = live_and_missing_attachments.last.size

  # One repository card per repo Dir in the folder's tree, keyed by node_id.
  def repo_cards
    @repo_cards ||= repo_dirs.index_by(&:node_id).transform_values do |dir|
      RepoCard.for(user:, dir:, root_node: repo_roots[dir.node_id], listing:, capabilities:)
    end
  end

  # The root's own card, for a project whose folder is itself a working tree: a synthetic Dir of the
  # loose rows and the tree. Git facts only (`readme: false`); the README is its own panel on every
  # project.
  def root_card
    return @root_card if defined?(@root_card)

    @root_card = if listing.available? && listing.root_repo?
      root_dir = Project::FolderListing::Dir.new(node_id: listing.folder_id, name: project.name,
                                                 path: listing.path, repo?: true,
                                                 children: listing.tree, files: listing.loose)
      RepoCard.for(user:, dir: root_dir, root_node: repo_roots[listing.folder_id], listing:,
                   capabilities:, readme: false)
    end
  end

  # The README file the panel shows and the editor edits, or nil. Readme.row_in is the one
  # preference order, so the panel that shows a README and the door that saves it agree on which
  # file.
  def readme_row
    return @readme_row if defined?(@readme_row)

    @readme_row = listing.available? ? Readme.row_in(listing.loose) : nil
  end

  # The README panel, rendered, or nil with nothing to show. A port read (a WAN one on
  # chunk_remote), so only when the panel shows. `image_link` answers a picture's URL, which is the
  # web layer's to know. Its live regions read the thumbnails and the tasks; `bom_lines` is nil when
  # the BOM panel is hidden, so a `bom` region loads the lines itself.
  def readme(image_link:)
    return @readme if defined?(@readme)

    @readme = readme_source && begin
      context = Readme::Live::Context.new(project:, listing:,
                                          bom_lines: (panel_layout.visible?("bom") ? bom_lines : nil),
                                          tasks:, entries:, thumbs: page_thumbs)
      Readme.render(readme_source, base_path: listing.path, index: listing.path_index,
                    link: RepoCard::DEFAULT_LINK, image_link:, context:)
    end
  end

  # Skipped when hidden: a port round trip and a git tag read per repository. `includes` avoids a
  # query per release (page_query_budget_test.rb).
  def releases
    @releases ||= panel_layout.visible?("releases") ? project.releases.includes(:files, :rich_text_notes).to_a : []
  end

  # One `stat_all` over every released file, never one `stat` per file. An absent key means the node
  # is no longer live, which the panel shows as "no longer in the library".
  def release_tokens
    @release_tokens ||= begin
      node_ids = releases.flat_map { |r| r.files.map(&:node_id) }.uniq
      node_ids.empty? ? {} : FileLayer.current.stat_all(user, node_ids:)
    end
  end

  # The release composer's tag picker, over the repositories this page already collected. Tags are
  # read only where the library is a local folder, asked of the capability, never an adapter class
  # (docs/invariants/git-editing.md). Elsewhere the tag is free text.
  def release_repos
    @release_repos ||= if panel_layout.visible?("releases") && capabilities.local_worktree?
      Release::Tags.among(repo_dirs, repo_roots)
    else
      []
    end
  end

  def project_models
    return @project_models if defined?(@project_models)

    @project_models = if panel_layout.visible?("models")
      project.models_panel(attached_node_ids: attachments.map(&:node_id))
    end
  end

  # One Node::VersionStacks result over every file a stacking panel draws, in one query. Every
  # folder beneath a stacking panel goes in, opened or not, so a folder opened with `at` finds its
  # stacks made; other panels' rows answer "not stacked".
  def stacks = @stacks ||= Node::VersionStacks.for_records(user, stacking_rows.map(&:node))

  # In a stacking panel a backup of a file beside it joins that file's stack instead of the Backups
  # group; one that stacks with nothing stays in Backups. This says which, per folder.
  def stacked_backups
    @stacked_backups ||= listing.backups.select { |row| stacks.stacked?(row.node_id) }
                                .group_by { |row| row.node.parent_node_id }
  end

  # Photos paints every image in the folder at any depth.
  def photo_rows = @photo_rows ||= Project::Photos.rows(listing:, entries:, page_nodes:)

  # The editor's image and cover pickers draw the folder's images.
  def folder_images = @folder_images ||= editing? ? listing.all_rows.select { |row| row.role == "image" } : []

  def folder_files = @folder_files ||= editing? ? listing.folder_file_paths : {}

  # The thumbnail union is exactly what this render paints, one term per painting surface.
  # ThumbnailMap.for backfills (creates a preview row and enqueues a render) for every id it is
  # handed, from a bounded budget: an id nothing paints wastes that budget, and a painted id the
  # union misses spins and ends as a badge. The recent row goes first, because the budget is spent
  # in order and that row tops the Files panel; model covers second. Only live block pictures and a
  # live cover: a dead id would spend a slot on something that renders nothing.
  def page_thumbs
    @page_thumbs ||= Previews::ThumbnailMap.for(
      user, recent_files.map(&:node_id) + model_cover_ids + tile_ids + photo_rows.map(&:node_id) +
            blocks.select(&:image?).filter_map(&:node_id).select { |id| page_nodes.key?(id) } +
            Array(readme_source&.image_node_ids) + (cover_node ? [ project.cover_node_id ] : [])
    )
  end

  # The files whose tiles carry the right-click menu: the recent row and the tiles, not the photos.
  def menu_node_ids = (recent_files.map(&:node_id) + tile_ids).uniq

  def tasks = @tasks ||= project.tasks.order(:position, :created_at).to_a

  def sheets = @sheets ||= project.sheets.to_a

  # Wiring and calculations are skipped when hidden: their panels are their only readers.
  def connections = @connections ||= panel_layout.visible?("wiring") ? project.connections.to_a : []

  def calculations = @calculations ||= panel_layout.visible?("calculations") ? project.calculations.to_a : []

  # A real object, because Action Text's rich_text_area reads its value from the form's object.
  def new_entry = @new_entry ||= project.build_log_entries.new

  # Which on-demand panels leave the page. Decided here and never in Project::Kind.layout_for: the
  # layout is shared with the public page, its feed, bundle and BOM CSV, which treat empty panels
  # their own way. A panel the maker hid stays hidden; `add` opens one visible on-demand panel for
  # this request and writes nothing. The editor shows every panel, so it has none.
  def absent_panels
    @absent_panels ||= if editing?
      []
    else
      ON_DEMAND.select { |key| panel_layout.visible?(key) && key != add_panel && !rows?(key) }
    end
  end

  # "Also in this project": hidden panels that hold rows (design-system.md rule 14). Never in the
  # editor, which draws every panel.
  def hidden_rows = @hidden_rows ||= editing? ? [] : project.hidden_rows(layout: panel_layout, sheets:)

  private

  # The folder before its rows may load. Only what reads the walk may be asked of it here
  # (`panel_folders`, `panel_folder_names`, `walk_path`, `root_repo?`); #listing is the same object
  # once the folders on screen are declared.
  def walk = @walk ||= project.folder_listing

  def capabilities = FileLayer.current.capabilities

  def saved_layout
    @saved_layout ||= project.panel_layout(folders: walk.panel_folders,
                                           blocks: blocks.map { |b| [ b.key, b.kind ] },
                                           root_repo: walk.root_repo?)
  end

  # The open folder of every panel that draws file cells: the folders on screen.
  def shown_dir_ids
    @shown_dir_ids ||= (walk.panel_folder_names.keys - untiled_panel_ids).map { |id| panel_paths.fetch(id, [ id ]).last }
  end

  # The depth-one panels this render draws no file cells for, as node ids off the walk: a folder
  # panel the maker hid (except in the editor, which draws hidden panels ghosted with their tiles),
  # and a panel in the browser view. The panel's view decides, never `repo?` alone.
  def untiled_panel_ids
    @untiled_panel_ids ||= walk.panel_folder_names.keys.select do |id|
      key = Project::Kind.folder_key(id)
      (!editing? && !panel_layout.visible?(key)) || panel_layout.view_for(key) == "browser"
    end
  end

  # The Dirs #untiled_panel_ids named, so the recent query can subtract them before its LIMIT and
  # the version stacks can skip their subtrees.
  def dirs_without_tiles
    @dirs_without_tiles ||= begin
      wanted = untiled_panel_ids.to_set
      find = ->(dirs) { dirs.flat_map { |d| (wanted.include?(d.node_id) ? [ d ] : []) + find.(d.children) } }
      find.(listing.tree)
    end
  end

  def all_attachments = @all_attachments ||= project.file_attachments.order(:position).to_a

  def live_and_missing_attachments
    @live_and_missing_attachments ||= all_attachments.partition { |a| page_nodes.key?(a.node_id) }
  end

  # Every repo? Dir at any depth, as full Dirs: RepoCard needs a repo's own files to find its
  # README, which FolderListing#repos discards.
  def repo_dirs = @repo_dirs ||= collect_repo_dirs(listing.tree)

  def collect_repo_dirs(dirs)
    dirs.flat_map { |d| (d.repo? ? [ d ] : []) + collect_repo_dirs(d.children) }
  end

  # The repo dirs' own nodes in one batched query, never one per repo: the number of repositories
  # grows with N (page_query_budget_test.rb). The folder's own node rides the same query.
  def repo_roots
    @repo_roots ||= user.nodes.present
                        .where(node_id: repo_dirs.map(&:node_id) + [ listing.folder_id ].compact, kind: "dir")
                        .index_by(&:node_id)
  end

  def readme_source
    return @readme_source if defined?(@readme_source)

    @readme_source = if listing.available? && panel_layout.visible?("readme")
      Readme.source(user:, rows: listing.loose)
    end
  end

  def stacking_rows
    skipped = dirs_without_tiles.flat_map(&:subtree_dir_ids).to_set
    owner = {}
    listing.tree.each do |dir|
      key = Project::Kind.folder_key(dir.node_id)
      next if skipped.include?(dir.node_id) || !panel_layout.stacked?(key)

      stacking_dirs(dir, skipped).each { |id| owner[id] = key }
    end
    owner[listing.folder_id] = "attachments" if listing.folder_id && panel_layout.stacked?("attachments")
    listing.all_rows.select { |row| owner.key?(row.node.parent_node_id) }
           .reject { |row| row.node_id == readme_row&.node_id }
  end

  # A folder panel's dir and every dir beneath it, less any `skipped`.
  def stacking_dirs(dir, skipped)
    [ dir.node_id ] + dir.children.reject { |child| skipped.include?(child.node_id) }
                         .flat_map { |child| stacking_dirs(child, skipped) }
  end

  # Tiles are the loose files, each shown folder's own files, and the backups drawn beside them; a
  # file in a folder nobody opened draws no tile.
  def tile_ids
    @tile_ids ||= begin
      on_screen = shown_dir_ids.to_set.add(listing.folder_id)
      listing.loose.map(&:node_id) +
        listing.backups.select { |row| !stacks.stacked?(row.node_id) || on_screen.include?(row.node.parent_node_id) }
               .map(&:node_id) +
        shown_dir_ids.flat_map { |id| listing.dir(id)&.files&.map(&:node_id) || [] }
    end
  end

  def model_cover_ids = project_models ? project_models.models.filter_map(&:cover_node_id) : []

  # The on-demand panel `add` opens for this request, or nil.
  def add_panel
    @add if @add.is_a?(String) && ON_DEMAND.include?(@add) && panel_layout.visible?(@add)
  end

  # Whether an on-demand panel holds a row. An empty BOM revision is no row: its lines are the rows.
  def rows?(key)
    case key
    when "build_log" then entries.any?
    when "tasks" then tasks.any?
    when "bom" then bom_lines.any?
    when "wiring" then connections.any?
    when "releases" then releases.any?
    when "sheets" then sheets.any?
    when "calculations" then calculations.any?
    end
  end
end
