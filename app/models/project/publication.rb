# Everything a public page may show, derived once. The page and the file route both ask this
# object, so "is this file public" has one answer; two spellings of the rule would drift into a
# file linked on the page that 404s, or worse, one delivered that nothing links.
#
# Permission is by ancestry or by attachment, never by the capped listing. A file past FILE_CAP
# or DIR_CAP is not rendered, but a README's link to it must still resolve and its URL still
# deliver. Ancestry (a live file whose parent chain reaches the project folder) says so;
# attachment (a row on the project or one of its build-log entries) covers files that live
# elsewhere in the library and are still the project's.
#
# It reads the owner's library in the owner's name: every port call and query is scoped to
# `project.user`, not the visitor. Nothing here consults a session.
class Project::Publication
  # Five parts, each with one job: whether a file is public at all (Permission), what the page
  # shows of the folder (HiddenFolders), where its links point (Links), the Atom feed (Feed) and the
  # zip (Bundle). They share this object's memos (layout, listing, `page_nodes`), which is why they
  # are parts, not neighbours.
  include Permission
  include HiddenFolders
  include Links
  include Feed
  include Bundle

  attr_reader :project, :owner, :listing, :tree

  def initialize(project)
    @project = project
    @owner = project.user
    @tree = Library::Tree.new(@owner)
    # One tree shared with the listing: it indexes every live dir the owner has, which `permits?`'s
    # ancestry walk needs, and a second would double the dir pluck.
    @listing = Project::FolderListing.new(@owner, project, tree: @tree)
  end

  def handle = owner.handle

  # One folder panel's content: the dir's own files under a nil label (the panel head names the
  # folder), then every nested subfolder holding files, labelled relative to this panel ("deep",
  # never "models/deep" or the library path).
  #
  # An empty answer makes the panel omit itself. A folder holding only backups counts as empty,
  # since backups are diverted out of `Dir#files` and a public page does not render them.
  #
  # Memoised per dir: the partial asks once for the emptiness test and once to render, and both
  # must be the same list.
  def folder_sections(dir)
    (@folder_sections ||= {})[dir.node_id] ||=
      (dir.files.any? ? [ [ nil, dir.files ] ] : []) + sections_under(dir.children, prefix: "#{dir.path}/")
  end

  # The folder's own root files, what the Files panel shows.
  def loose_rows = listing.loose

  # The Dir behind one `folder:<node_id>` key. Never nil for a key this page renders: the layout is
  # built from the same `listing.tree` and drops every key outside it.
  def folder_dir(key) = listing.tree.find { |dir| dir.node_id == layout.folder_id(key) }

  # The owner's panel layout, honoured for a visitor. Delegated rather than recomputed, so the
  # maker's page and a visitor's cannot disagree about what is hidden.
  #
  # Which panels have a public face is the template's question: public/projects/_page.html.erb's
  # partial map, whose absent keys define "private only".
  #
  # One memoised layout per page, so the page, the manifest, the feed and the CSV cannot disagree
  # about an arrangement. It must know the folders, the blocks and whether the root is a
  # repository, or the totality rule would silently drop those panels from the visitor's page.
  def layout = @layout ||= project.panel_layout(folders: listing.panel_folders,
                                                blocks: blocks.map { |b| [ b.key, b.kind ] },
                                                root_repo: listing.root_repo?)

  # The project's content blocks, one query, read once for both `layout` and the loop: a block
  # created between two reads would reach the template as a key with no row.
  def blocks = @blocks ||= project.blocks.to_a

  def blocks_by_key = @blocks_by_key ||= blocks.index_by(&:layout_key)

  # An image block answers to all three of the page's rules: the node must be live (from
  # `page_nodes`), permitted, and not under a folder the maker hid (`#shown?`). Otherwise hiding a
  # folder would leave its pictures on the page. nil makes the block render nothing.
  def block_image_node(block)
    node = page_nodes[block.node_id]
    node if node && shown?(node)
  end

  # A file block's file answers to the same three rules; one method, two names, so the two kinds
  # cannot drift.
  alias block_file_node block_image_node

  def visible_panels = layout.visible

  # Step one of the README: read and parse, so `#thumbs` can fold its image regions into the page's
  # one thumbnail query. `defined?` because nil (no README) is a real answer.
  def readme_source
    return @readme_source if defined?(@readme_source)

    @readme_source = Readme.source(user: owner, rows: listing.loose)
  end

  # The folder's own README, rendered live through the public seam, or nil when it holds none.
  #
  # `base_path` is the folder's own library path, not "": `listing.path_index` keys on full library
  # paths, and a base that is not the README's real directory resolves nothing, so its links
  # quietly become plain text (pinned in test/models/readme_test.rb).
  #
  # Every directive renders here, tasks included: the maker put the region in on purpose. Links are
  # the public byte and preview URLs; a BOM part that is an inventory item is a name, never a link.
  def readme
    return @readme if defined?(@readme)

    source = readme_source
    @readme = source && Readme.render(
      source, base_path: listing.path, index: listing.path_index,
      link: ->(id) { file_url_for(id) }, image_link: ->(id) { image_url_for(id) },
      context: Readme::Live::Context.new(user: owner, project:, listing:, bom_lines:, tasks:, entries:, thumbs:)
    )
  end

  def tasks = @tasks ||= project.tasks.order(:position, :created_at).to_a

  # The README's own row, or nil, so the bundle manifest can name it without rendering.
  # `Readme.row_in` owns the preference order.
  def readme_row
    return @readme_row if defined?(@readme_row)

    @readme_row = Readme.row_in(listing.loose)
  end

  def entries
    @entries ||= project.build_log_entries.includes(:file_attachments, :rich_text_body)
                        .reorder(logged_at: :desc).to_a
  end

  def bom_lines
    @bom_lines ||= (bom = project.current_bom) ? bom.lines.includes(:inventory_item, :supplier).to_a : []
  end

  def connections = @connections ||= project.connections.to_a

  # Newest first, the association's order. `:rich_text_notes` avoids a query per release
  # (page_query_budget_test.rb measures it).
  def releases
    @releases ||= project.releases.includes(:files, :rich_text_notes).to_a
  end

  # One `stat_all` over every file of every release shown, so "changed since this release" is
  # constant in N, asked in the owner's name. An absent key means the node is no longer live
  # (§14a).
  def release_tokens
    @release_tokens ||= begin
      ids = releases.flat_map { |r| r.files.map(&:node_id) }.uniq
      ids.empty? ? {} : FileLayer.current.stat_all(owner, node_ids: ids)
    end
  end

  # Every KiCad schematic/board in the folder, name-ordered, reading the same extension list as the
  # private page so the two never name different formats.
  def kicad_rows
    # From `#shown_rows`, so never a hidden folder's board: the first row is what the KiCanvas embed
    # loads.
    @kicad_rows ||= shown_rows
                    .select { |row| FilesController::KICANVAS_EXTS.include?(File.extname(row.node.name).delete(".").downcase) }
                    .sort_by { |row| row.node.name }
  end

  # Repo cards for every working tree in the folder, keyed by dir node_id, in one batched query.
  # The card's README links go through this page's file route, not `/files/:id`, which a visitor
  # cannot open.
  def repo_cards
    @repo_cards ||= begin
      # Not a hidden folder's repository: the card would publish the owner's library path, the
      # README and links into the folder they hid.
      dirs = flatten_dirs(listing.tree).select(&:repo?).reject { |dir| hidden_dir?(dir.node_id) }
      roots = owner.nodes.present.where(node_id: dirs.map(&:node_id), kind: "dir").index_by(&:node_id)
      dirs.index_by(&:node_id).transform_values do |dir|
        RepoCard.for(user: owner, dir:, root_node: roots[dir.node_id], listing:,
                            capabilities: FileLayer.current.capabilities,
                            link: ->(id) { file_url_for(id) })
      end
    end
  end

  # Photos, from the shared Project::Photos definition so the two pages cannot drift.
  def photo_rows
    # Minus whatever sits under a hidden folder, on the visitor's page only. The Photos panel cannot
    # be hidden, so otherwise a hidden folder's pictures would show one panel down. The maker's
    # page keeps every photo, since hiding there arranges rather than publishes.
    # `permitted_page_nodes`, not `page_nodes`: an entry photo the file route refuses is not shown.
    @photo_rows ||= Project::Photos.rows(listing:, entries:, page_nodes: permitted_page_nodes)
                                        .reject { |row| hidden?(row.node) }
  end

  # The cover, permitted. A chosen cover is a raw column nothing validates, so it can name a node
  # outside the folder, a tombstone, or a file the project has no claim on. An unpermitted cover
  # renders nothing. nil is a real answer, hence `defined?`.
  def cover_node
    return @cover_node if defined?(@cover_node)

    id = project.cover_node_id
    node = id && owner.nodes.present.find_by(node_id: id)
    # Shown, not merely permitted: a hidden folder's image must not become the hero. `#shown?`
    # decides by ancestry, so a cover past FILE_CAP is treated like any other.
    @cover_node = (node if node && shown?(node))
  end

  # Live nodes for everything the page shows that is not in the listing, in one query.
  def page_nodes
    @page_nodes ||= begin
      ids = entries.flat_map { |e| e.file_attachments.map(&:node_id) } + bom_lines.filter_map(&:node_id) +
            # Release files must be in this union: the releases panel resolves each node here
            # before asking `permits?`, so a missing one loses its download link.
            releases.flat_map { |r| r.files.map(&:node_id) } +
            # Image and file blocks likewise resolve here first, or render nothing.
            blocks.filter_map(&:node_id)
      ids.empty? ? {} : owner.nodes.present.where(node_id: ids.uniq).index_by(&:node_id)
    end
  end

  # A page node the page may serve, or nil. `page_nodes` holds every live node the page refers to,
  # permitted or not; a reader that wants a node to show takes it from here and so cannot forget to
  # ask `permits?`. No query of its own.
  def permitted_node(node_id) = permitted_page_nodes[node_id]

  def permitted_page_nodes
    @permitted_page_nodes ||= page_nodes.select { |_id, node| permits?(node) }
  end

  # The thumbnail map is what this page paints, one term per surface, the hero first:
  #   * the hero                                → `#cover_node`
  #   * the Files panel and every folder panel  → `#shown_rows` (the Photos panel's folder images too)
  #   * the build log and the Photos panel      → the entry photos still live, out of `page_nodes`
  #   * an image block                          → `#block_image_node`
  # Not everything the page might reference: `ThumbnailMap.for` backfills on an anonymous GET, so
  # extra ids would queue renders nobody sees. The order is the backfill budget's walk order, so
  # the hero renders first.
  #
  # Ready thumbnails only: nothing here polls, so a pending row reads as a static badge
  # (files-preview.md).
  def thumbs
    @thumbs ||= Previews::ThumbnailMap.for(
      owner,
      [ cover_node&.node_id ] + shown_rows.map(&:node_id) +
        entries.flat_map(&:file_attachments).map(&:node_id).select { |id| page_nodes.key?(id) } +
        blocks.select { |block| block.kind == "image" }.filter_map { |block| block_image_node(block)&.node_id } +
        # The README's live pictures, only when its panel shows.
        (panel_visible?("readme") ? Array(readme_source&.image_node_ids) : [])
    )
  end

  # Whether one panel has a public face, asked by the documents beside the page (the feed, the
  # bundle manifest, the BOM CSV). A panel the maker hid must be hidden from those too.
  def panel_visible?(key) = layout.visible?(key.to_s)

  private

  # The one section walk, for `#sections` and `#folder_sections`: depth-first, a dir before its
  # children, dirs with no files of their own skipped.
  #
  # Names are folder-relative: `dir.path` is the owner's library path, not the visitor's
  # vocabulary. The caller says what prefix to strip.
  def sections_under(dirs, prefix:)
    dirs.flat_map do |dir|
      (dir.files.any? ? [ [ dir.path.delete_prefix(prefix), dir.files ] ] : []) +
        sections_under(dir.children, prefix:)
    end
  end

  def flatten_dirs(dirs) = dirs.flat_map { |d| [ d ] + flatten_dirs(d.children) }
end
