# Everything the maker's own project page shows ("the hub", docs/invariants/design-system.md),
# loaded once per request. ProjectsController#show builds one and its templates read it; what only
# the request can say (the editor flag, the panel `?add=` opens) stays in the controller.
# Project::Publication is the same idea for the public page.
#
# Every reader is memoised and loads on first use, so a reader's order is its dependencies. Two
# things here are rules, not arrangements:
#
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

  # `add` names an on-demand panel to open for this request.
  def initialize(project, editing: false, add: nil)
    @project = project
    @user = project.user
    @editing = editing
    @add = add
  end

  # Edit mode turns on chrome only; every load is the same, except that the editor hides no empty
  # panel.
  def editing? = @editing

  # The folder is what the page shows; #attachments stay the file-to-project relation (detach,
  # cover, the missing count). Building this never mints a folder.
  def listing = @listing ||= project.folder_listing

  # The Files section: Loose, then a row per subfolder with its newest files. The maker sees every
  # folder; Project::Publication builds the same object without the hidden ones.
  def files = @files ||= Project::FilesSection.new(listing)

  # The saved layout: what the page draws and in what order.
  def panel_layout = @panel_layout ||= project.panel_layout

  # What the editor calls each panel.
  def panel_labels = Project::PANEL_LABELS

  # :rich_text_body avoids a query per entry (page_query_budget_test.rb). Never skipped: the on-demand
  # rule and the README's live regions read these whatever the Log panel does.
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

  # The page's one live-node index: every node an attachment, a build-log photo, a BOM file line or
  # the cover names, in one query. A missing key means "tombstoned or gone", so a dead
  # picture renders nothing where a poll cell would spin forever. A chosen cover is an unvalidated
  # column, which is why it is in the union.
  def page_nodes
    @page_nodes ||= user.live_nodes(
      all_attachments.map(&:node_id) + entries.flat_map { |e| e.file_attachments.map(&:node_id) } +
      bom_lines.filter_map(&:node_id) + [ project.cover_node_id ].compact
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

  # One Node::VersionStacks result over every file the Files section draws and every backup, in one
  # query, when the project stacks (Project#stacking?); with stacking off nothing is stacked.
  def stacks
    @stacks ||= Node::VersionStacks.for_records(user, project.stacking? ? (files.rows + listing.backups).map(&:node) : [])
  end

  # A backup of a file beside it joins that file's stack instead of the Backups row; one that
  # stacks with nothing stays in Backups. This says which, per folder.
  def stacked_backups
    @stacked_backups ||= listing.backups.select { |row| stacks.stacked?(row.node_id) }
                                .group_by { |row| row.node.parent_node_id }
  end

  # The editor's cover picker draws the folder's images.
  def folder_images = @folder_images ||= editing? ? listing.all_rows.select { |row| row.role == "image" } : []

  # The thumbnail union is exactly what this render paints, one term per painting surface.
  # ThumbnailMap.for backfills (creates a preview row and enqueues a render) for every id it is
  # handed, from a bounded budget: an id nothing paints wastes that budget, and a painted id the
  # union misses spins and ends as a badge. The Files section's tiles go first, each row's visible
  # five ahead of the rest (FilesSection#rows), because the budget is spent in order. Every backup
  # is drawn, in the Backups row or in its stack. A Log entry's photos are their own term, only the
  # live ones (the entry draws a photo only when `page_nodes` has it): they usually sit outside the
  # folder, so no tile puts them here. The editor's cover picker paints every image in the folder
  # at any depth, most of which no tile draws (`folder_images` is empty outside the editor). Only a
  # live cover: a dead id would spend a slot on something that renders nothing.
  def page_thumbs
    @page_thumbs ||= Previews::ThumbnailMap.for(
      user, tile_ids + entry_photo_ids + folder_images.map(&:node_id) +
            Array(readme_source&.image_node_ids) + (cover_node ? [ project.cover_node_id ] : [])
    )
  end

  # The files whose tiles carry the right-click menu: every tile, not the Log's photos.
  def menu_node_ids = tile_ids

  def tasks = @tasks ||= project.tasks.order(:position, :created_at).to_a

  def sheets = @sheets ||= project.sheets.to_a

  # Wiring and calculations are skipped when hidden: their panels are their only readers.
  def connections = @connections ||= panel_layout.visible?("wiring") ? project.connections.to_a : []

  def calculations = @calculations ||= panel_layout.visible?("calculations") ? project.calculations.to_a : []

  # A real object, because Action Text's rich_text_area reads its value from the form's object.
  def new_entry = @new_entry ||= project.build_log_entries.new

  # Which on-demand panels leave the page. Decided here and never in Project::PanelLayout.layout_for: the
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

  private

  def capabilities = FileLayer.current.capabilities

  def all_attachments = @all_attachments ||= project.file_attachments.order(:position).to_a

  def live_and_missing_attachments
    @live_and_missing_attachments ||= all_attachments.partition { |a| page_nodes.key?(a.node_id) }
  end

  # Every repo? Dir beneath the folder, at any depth: the release composer's tag picker
  # (Release::Tags.among).
  def repo_dirs = @repo_dirs ||= collect_repo_dirs(listing.tree)

  def collect_repo_dirs(dirs)
    dirs.flat_map { |d| (d.repo? ? [ d ] : []) + collect_repo_dirs(d.children) }
  end

  # The repo dirs' own nodes in one batched query, never one per repo: the number of repositories
  # grows with N (page_query_budget_test.rb). The folder's own node, which the root card reads,
  # rides the same query.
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

  # Every tile the page draws: the Files section's rows, then every backup, in the Backups row or
  # in its stack.
  def tile_ids = @tile_ids ||= (files.rows.map(&:node_id) + listing.backups.map(&:node_id)).uniq

  # The Log entries' photos that are still live, the ones projects/_log_entry draws.
  def entry_photo_ids
    entries.flat_map(&:file_attachments).map(&:node_id).select { |id| page_nodes.key?(id) }
  end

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
