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

  # The page's Files section: Loose, then a row per subfolder with its newest files, less the
  # folders the maker left off the public page (Project#hidden_folder_ids). The same object the
  # maker's page draws, so the two cannot disagree about what a row holds.
  def files = @files ||= Project::FilesSection.new(listing, hidden: project.hidden_folder_ids)

  # The owner's panel layout, honoured for a visitor. Delegated rather than recomputed, so the
  # maker's page and a visitor's cannot disagree about the arrangement or which fixed panels are
  # hidden. Which folders a visitor sees is not the layout's: see #visible_panels.
  #
  # Which panels have a public face is the template's question: public/projects/_page.html.erb's
  # partial map, whose absent keys define "private only".
  #
  # One memoised layout per page, so the page, the manifest, the feed and the CSV cannot disagree
  # about an arrangement. It must know the folders and whether the root is a repository, or the
  # totality rule would silently drop those panels from the visitor's page.
  def layout = @layout ||= project.panel_layout(folders: listing.panel_folders, root_repo: listing.root_repo?)

  # The layout's order, tabs kept, minus the panels the layout hides. A folder key yields nothing:
  # a folder is a row of the Files section, and which ones a visitor sees is the Publishing tab's
  # (Project#hidden_folder_ids), never the layout's.
  def visible_panels
    @visible_panels ||= layout.order.reject { |key| layout.folder?(key) || layout.hidden?(key) }
  end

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
      context: Readme::Live::Context.new(project:, listing:, bom_lines:, tasks:, entries:, thumbs:)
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
            releases.flat_map { |r| r.files.map(&:node_id) }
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
  #   * the Files section                       → `#files`' rows, each row's visible tiles first
  #   * the build log                           → the entry photos still live, out of `page_nodes`
  # Not everything the page might reference: `ThumbnailMap.for` backfills on an anonymous GET, so
  # extra ids would queue renders nobody sees. The order is the backfill budget's walk order, so
  # the hero renders first.
  #
  # Ready thumbnails only: nothing here polls, so a pending row reads as a static badge
  # (files-preview.md).
  def thumbs
    @thumbs ||= Previews::ThumbnailMap.for(
      owner,
      [ cover_node&.node_id ] + files.rows.map(&:node_id) +
        entries.flat_map(&:file_attachments).map(&:node_id).select { |id| page_nodes.key?(id) } +
        # The README's live pictures, only when its panel shows.
        (panel_visible?("readme") ? Array(readme_source&.image_node_ids) : [])
    )
  end

  # Whether one panel has a public face, asked by the documents beside the page (the feed, the
  # bundle manifest, the BOM CSV). A panel the maker hid must be hidden from those too. It reads
  # #visible_panels, so a folder key, which is no panel on this page, answers false.
  def panel_visible?(key) = visible_panels.include?(key.to_s)
end
