# EVERYTHING A PUBLIC PAGE MAY SHOW, DERIVED ONCE (stage 3, S3-4; spec §2.5, §2.6). The page and
# the file route both ask this object, so "is this file public" has ONE answer. That is the whole
# reason it exists: a page that decided what to render and a route that decided what to deliver
# would be two spellings of one rule, and the pair that drifts is the pair where a file is
# linked on the page and 404s, or worse is delivered while nothing links it.
#
# PERMISSION IS BY ANCESTRY OR BY ATTACHMENT, NEVER BY THE CAPPED LISTING. A file past
# Project::FolderListing::FILE_CAP, or inside a repository the DIR_CAP walk never entered, is not
# rendered on the page — but a README's own link to it must still resolve, and a visitor who was
# handed that URL must still get the bytes. Ancestry (a live file whose parent chain reaches the
# project folder) is what says so; attachment (a file_attachments row on the project or on
# one of its build-log entries) covers the Linked file and the entry photo that live ELSEWHERE in
# the library and are still the project's.
#
# IT READS THE OWNER'S LIBRARY IN THE OWNER'S NAME. Every port call and every query below is
# scoped to `project.user`, who is not the person making the request — a visitor has no library
# of their own for a node_id to resolve against. Nothing here consults a session; the controllers
# above it cannot (Public::BaseController stands on ActionController::Base).
class Project::Publication
  # ONE OBJECT, FIVE PARTS, each with one job: whether a file is public at all (Permission), what
  # the page shows of the folder (HiddenFolders), where its links point (Links), the Atom feed
  # (Feed) and the zip (Bundle). This file keeps the page's content. They share this object's
  # memos — the layout, the listing, `page_nodes` — which is why they are parts, not neighbours.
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
    # ONE tree shared with the listing: it already indexes every live dir the owner has, which is
    # what `permits?`'s ancestry walk needs, and building a second would double the dir pluck.
    @listing = Project::FolderListing.new(@owner, project, tree: @tree)
  end

  def handle = owner.handle

  # ONE FOLDER PANEL'S CONTENT (2026-09-08, folder panels; spec §5): the dir's OWN files under a
  # nil label — the panel head already names the folder — then every nested subfolder that holds
  # files, labelled RELATIVE TO THIS PANEL ("deep", never "models/deep" and never the library
  # path). Depth one is a panel, everything below it is a sub-heading inside that panel (spec
  # decision 3), which is what this walk draws.
  #
  # An EMPTY answer is what makes the panel omit itself (public/projects/_folder_panel): a folder
  # holding nothing but backups counts as empty here, because `#bucket` already diverted those
  # out of `Dir#files` and a public page does not render them at all.
  #
  # Memoised per dir: the partial asks once for the emptiness test and once to render, and both
  # must be the same list.
  def folder_sections(dir)
    (@folder_sections ||= {})[dir.node_id] ||=
      (dir.files.any? ? [ [ nil, dir.files ] ] : []) + sections_under(dir.children, prefix: "#{dir.path}/")
  end

  # The folder's OWN root files — what the Files panel shows now that every subfolder is a panel
  # of its own (spec decision 4: the Files panel keeps the folder ROOT).
  def loose_rows = listing.loose

  # The Dir behind one `folder:<node_id>` key. NEVER nil for a key this page renders: `#layout`
  # is built from `listing.panel_folders`, which is this same `listing.tree`, and the layout
  # drops every key outside that vocabulary (Project::Kind's totality rule) — so a branch
  # here would be dead code standing in for an argument.
  def folder_dir(key) = listing.tree.find { |dir| dir.node_id == layout.folder_id(key) }

  # THE OWNER'S OWN PANEL LAYOUT, HONOURED FOR A VISITOR (stage 4, S4-7; story 6.5). Delegated
  # rather than recomputed, so the maker's page and a visitor's cannot disagree about what is
  # hidden — the same argument #photo_rows makes for delegating to Project::Photos. Reads two
  # columns off a row this object already holds: no query, and no session (Public::BaseController
  # stands on ActionController::Base and has none to read).
  #
  # WHICH OF THESE HAVE A PUBLIC FACE IS THE TEMPLATE'S QUESTION, not this one's — see
  # public/projects/_page.html.erb's partial map, whose absent keys (tasks, sheets, publish) are
  # the whole definition of "private only".
  #
  # ONE LAYOUT PER PAGE, MEMOISED, AND IT KNOWS THE FOLDERS (2026-09-08, folder panels). Every
  # question this object answers about the arrangement — which panels render, which folders are
  # hidden, which view a folder opens in, whether a side document exists — comes off this one
  # value, so the page, the manifest, the feed and the CSV cannot disagree about an arrangement
  # the maker saved once. `listing.panel_folders` is the tree the constructor already built plus
  # ONE query for the OWNER's shelves (2026-10-20: a shelf's default view and group shape the
  # visitor's page too), memoised on the listing, so asking here costs one constant query.
  #
  # AND IT KNOWS THE BLOCKS (2026-09-09, content blocks): a block is a panel of the layout, so its
  # key has to be in the vocabulary here or the maker's own order would be filtered down to the
  # panels alone on the page a visitor sees — every block dropped, silently, by the totality rule.
  #
  # AND WHETHER THE FOLDER IS A REPOSITORY (2026-11-19): Files keeps the full width a repository
  # needs on both pages, from the same listing's in-memory answer.
  def layout = @layout ||= project.panel_layout(folders: listing.panel_folders,
                                                blocks: blocks.map { |b| [ b.key, b.kind ] },
                                                root_repo: listing.root_repo?)

  # THE PROJECT'S CONTENT BLOCKS, ONE QUERY, memoised for the page like everything else here. Read
  # BEFORE `layout` needs them and indexed for the loop, one read for both — a block created
  # between two reads would otherwise reach the template as a key with no row.
  def blocks = @blocks ||= project.blocks.to_a

  def blocks_by_key = @blocks_by_key ||= blocks.index_by(&:layout_key)

  # AN IMAGE BLOCK IS DERIVED CONTENT (spec §6), so it answers to all three of the page's rules
  # at once: the node must be LIVE (it comes from `page_nodes`), and `#shown?` — PERMITTED
  # (`permits?` is the one answer to "is this file public") and not under a folder the maker hid,
  # at any depth. Hiding a folder takes its pictures off this page, and an image block naming one
  # would be the Photos leak with a caption under it. nil is the whole answer: the block then
  # renders nothing at all, like a cover that is not permitted.
  def block_image_node(block)
    node = page_nodes[block.node_id]
    node if node && shown?(node)
  end

  # A FILE BLOCK'S FILE ANSWERS TO THE SAME THREE RULES AS AN IMAGE BLOCK'S PICTURE (2026-11-19,
  # embedded files): live, permitted, not under a hidden folder. One method, two names, so the two
  # kinds cannot drift into asking different questions about one node.
  alias block_file_node block_image_node

  def visible_panels = layout.visible

  # STEP ONE OF THE README (2026-11-05, live regions): read and parse, so `#thumbs` can fold the
  # `image` regions' node ids into the page's one thumbnail query. `defined?` rather than `||=`
  # because nil is a real answer here (no README at all).
  def readme_source
    return @readme_source if defined?(@readme_source)

    @readme_source = Readme.source(user: owner, rows: listing.loose)
  end

  # The FOLDER's own README, rendered LIVE through the public seam, or nil when it holds none.
  #
  # `base_path` IS THE FOLDER'S OWN LIBRARY PATH, NOT "": `listing.path_index` keys on full
  # library paths ("Projects/desk-lamp/models/base.stl"), so a README at the folder root
  # resolves `models/base.stl` against `listing.path` ("Projects/desk-lamp"). A base that is
  # not the README's real directory resolves NOTHING and the links quietly become plain text —
  # pinned in test/models/readme_test.rb ("a base_path that is not the README's own
  # directory resolves nothing").
  #
  # EVERY DIRECTIVE RENDERS HERE, tasks included (spec §5): the maker put the region in the README
  # on purpose, and the bundle already ships the file with its snapshot. The links are the public
  # byte and preview URLs; a BOM part that is an inventory item is a name, never a link.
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

  # The README's own ROW, or nil — the same row `#readme` renders, asked for as a row so the
  # bundle manifest can name it (`readme_path`) without rendering anything. `Readme.row_in`
  # owns the preference order; see its comment for why this is not a second `find` here.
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

  # RELEASES (stage 3, S3-5), newest first -- the association's own order. `:rich_text_notes` is
  # the association Action Text gives `has_rich_text :notes`; without it a page of ten releases
  # costs ten extra round-trips, which is exactly what page_query_budget_test.rb measures.
  def releases
    @releases ||= project.releases.includes(:files, :rich_text_notes).to_a
  end

  # ONE `stat_all` over every file of every release shown, so "changed since this release" is
  # constant in N -- the private panel's own rule (ProjectsController#show), asked here in the
  # OWNER's name, since a visitor has no library for a node_id to resolve against. An absent key
  # is the port's answer for a node that is no longer live (§14a).
  def release_tokens
    @release_tokens ||= begin
      ids = releases.flat_map { |r| r.files.map(&:node_id) }.uniq
      ids.empty? ? {} : FileLayer.current.stat_all(owner, node_ids: ids)
    end
  end

  # Every KiCad schematic/board anywhere in the folder, name-ordered — the private page's own
  # rule (projects/_schematics.html.erb), reading the SAME extension list so the two surfaces can
  # never name a different set of formats.
  def kicad_rows
    # FROM `#shown_rows`, SO NEVER A HIDDEN FOLDER'S BOARD (folder panels, decision 2; found in
    # review): the first row is the file the page's KiCanvas embed loads, so a hidden folder's
    # board was the picture on the page.
    @kicad_rows ||= shown_rows
                    .select { |row| FilesController::KICANVAS_EXTS.include?(File.extname(row.node.name).delete(".").downcase) }
                    .sort_by { |row| row.node.name }
  end

  # Repo cards for every working tree in the folder, keyed by dir node_id (the private page's
  # collect_repo_dirs shape). ONE batched query for every repo on the page, never one per repo —
  # the same argument ProjectsController#show's own comment makes. The card's README links are
  # resolved through THIS page's file route, not `/files/:id`, which a visitor cannot open.
  def repo_cards
    @repo_cards ||= begin
      # NOT A HIDDEN FOLDER'S REPOSITORY (folder panels, decision 2; found in review): the maker's
      # page renders the card INSIDE the folder panel, so hiding the folder hid the card there
      # while this page went on rendering it after the panel loop — the owner's library path, the
      # README and a public link into the folder they had hidden.
      dirs = flatten_dirs(listing.tree).select(&:repo?).reject { |dir| hidden_dir?(dir.node_id) }
      roots = owner.nodes.present.where(node_id: dirs.map(&:node_id), kind: "dir").index_by(&:node_id)
      dirs.index_by(&:node_id).transform_values do |dir|
        RepoCard.for(user: owner, dir:, root_node: roots[dir.node_id], listing:,
                            capabilities: FileLayer.current.capabilities,
                            link: ->(id) { file_url_for(id) })
      end
    end
  end

  # Photos: every image-role row in the folder plus every live entry photo, deduped, in name
  # order. An entry photo usually lives OUTSIDE the folder (the upload door puts it wherever the
  # user pointed it), which is why it is fetched from `page_nodes` rather than the listing.
  # THE DEFINITION MOVED TO Project::Photos when the PRIVATE project page grew the same
  # gallery (stage 4, S4-1): two pages showing "this project's photos" must not drift about what
  # counts as one, so this reads the shared answer rather than keeping a second copy of it.
  def photo_rows
    # MINUS WHATEVER SITS UNDER A HIDDEN FOLDER, ON THE VISITOR'S PAGE ONLY (folder panels,
    # decision 2). The Photos panel cannot be hidden (`ALWAYS`), so without this a folder the
    # maker hid would keep showing its pictures one panel down. The maker's own page keeps every
    # photo, since hiding a panel there arranges the page rather than publishing it. An entry
    # photo is asked the same question as a folder image. One that lives outside the folder is
    # never under a hidden one, so it stays.
    # `permitted_page_nodes`, NOT `page_nodes`: an entry photo the file route refuses is not a
    # photo this page shows (see #permitted_node).
    @photo_rows ||= Project::Photos.rows(listing:, entries:, page_nodes: permitted_page_nodes)
                                        .reject { |row| hidden?(row.node) }
  end

  # THE COVER, PERMITTED (stage 4, S4-5; story 5.7). `Project#cover_node_id` derives one
  # from the attachments when none is chosen, and a CHOSEN cover is a raw column nothing
  # validates (ProjectsController#project_params) — so it can name a node outside the folder, a
  # tombstone, or a file this project has no claim on at all. `permits?` is the ONE answer to "is
  # this file public" and it answers here too: an unpermitted cover renders NOTHING rather than
  # becoming the page's largest picture. nil is a real answer, hence `defined?` and not `||=`.
  def cover_node
    return @cover_node if defined?(@cover_node)

    id = project.cover_node_id
    node = id && owner.nodes.present.find_by(node_id: id)
    # SHOWN, NOT MERELY PERMITTED (folder panels, decision 2): the hero is the page's largest
    # picture, and a hidden folder's image as the hero is the Photos leak in its biggest frame.
    # `#shown?` decides that by ancestry, so a cover past FILE_CAP is refused like any other.
    @cover_node = (node if node && shown?(node))
  end

  # Live nodes for everything the page shows that is not in the listing: entry photos and BOM
  # file targets. ONE query, regardless of how many of either there are.
  def page_nodes
    @page_nodes ||= begin
      ids = entries.flat_map { |e| e.file_attachments.map(&:node_id) } + bom_lines.filter_map(&:node_id) +
            # RELEASE FILES JOIN THIS UNION, AND THE PANEL CANNOT RENDER A LINK WITHOUT IT
            # (stage 3, S3-5). public/projects/_releases resolves each row's node HERE and only
            # then asks `permits?`, so a release file left out of this list is not merely
            # un-batched: MEASURED, every download link disappears and a file sitting in the
            # folder reads "no longer available", while page_query_budget_test.rb stays green,
            # because a check that is never reached costs no queries. What the index buys on TOP
            # of that is the batching -- `permits?` answers `visible_entry?` from
            # `visible_page_ids` for a node it finds here and with its own one-row query for one
            # it does not, the per-line cost the BOM's own comment records above.
            releases.flat_map { |r| r.files.map(&:node_id) } +
            # AN IMAGE BLOCK'S PICTURE JOINS FOR THE SAME REASON A RELEASE FILE DOES (2026-09-09,
            # content blocks): `block_image_node` resolves the node HERE and only then asks
            # `permits?`, so a block left out of this list renders nothing at all — and the file
            # is usually IN the listing, which is exactly what makes the omission invisible until
            # someone looks at the page.
            blocks.filter_map(&:node_id)
      ids.empty? ? {} : owner.nodes.present.where(node_id: ids.uniq).index_by(&:node_id)
    end
  end

  # A PAGE NODE THE PAGE MAY SERVE, OR NIL. `page_nodes` holds every LIVE node the page refers
  # to, permitted or not, so whoever reads it holds a node object for a file that may be private
  # and has to remember to ask `permits?` before using its name or linking it. The BOM and the
  # releases panel ask. The build log and the photo list did not: "live" was enough for them, so
  # an entry photo `permits?` refuses (a dot-file, or one beneath a `.git` folder) was drawn with
  # its name and a link that the file route answered with 404. A reader that wants a node to SHOW
  # takes it from here and cannot forget. `permits?` is still the only authority, and this costs
  # no query of its own: it answers from `visible_page_ids` and the tree, which the page loads
  # once. (#thumbs still asks only "live" for entry photos: a thumbnail row for a file the page
  # never draws is reachable by nobody, and no test could tell the two apart.)
  def permitted_node(node_id) = permitted_page_nodes[node_id]

  def permitted_page_nodes
    @permitted_page_nodes ||= page_nodes.select { |_id, node| permits?(node) }
  end

  # THE THUMBNAIL MAP IS WHAT THIS PAGE PAINTS, one term per painting surface, the hero first
  # (2026-10-19, F-S14-1):
  #   * the hero                                → `#cover_node`
  #   * the Files panel and every folder panel  → `#shown_rows` (the Photos panel's folder images too)
  #   * the build log and the Photos panel      → the entry photos still live, out of `page_nodes`
  #   * an image block                          → `#block_image_node`
  # It was `listing.node_ids + page_nodes.keys`: everything the page might REFERENCE. That was wrong
  # in both directions. `ThumbnailMap.for` backfills on an anonymous GET, so it queued renders for
  # backups, for a hidden folder's files and for BOM and release targets, none of which this page
  # draws. And a cover attached from outside the folder was in neither source, so that hero never
  # showed a ready thumbnail. The build log paints its photos wherever they live, because an entry
  # is authored, so that term is not filtered by folder. Whether a PANEL is hidden is not asked
  # here, so a hidden build log's photos and a hidden block's picture stay in the map. Both are
  # permitted, and there are few of them. The order is the backfill budget's walk order
  # (Previews::ThumbnailMap), so the hero renders first. It is all in memory over rows the
  # page already loaded, and `.for` costs the same queries for one more id.
  #
  # READY THUMBNAILS ONLY on a public page — `ThumbnailMap.for` still backfills, which is what
  # makes a first visit start the renders, but nothing here polls: `files/_thumb` renders the
  # spinner markup for a pending row, and a spinner turns only inside a poll cell (components.css),
  # so with none here it reads as a static badge rather than a promise the page will never keep
  # (files-preview.md).
  def thumbs
    @thumbs ||= Previews::ThumbnailMap.for(
      owner,
      [ cover_node&.node_id ] + shown_rows.map(&:node_id) +
        entries.flat_map(&:file_attachments).map(&:node_id).select { |id| page_nodes.key?(id) } +
        blocks.select { |block| block.kind == "image" }.filter_map { |block| block_image_node(block)&.node_id } +
        # THE README'S LIVE PICTURES, only when its panel shows — a hidden README is never read here.
        (panel_visible?("readme") ? Array(readme_source&.image_node_ids) : [])
    )
  end

  # WHETHER ONE PANEL HAS A PUBLIC FACE ON THIS PROJECT (hardening, 2026-09-08; tinkerex#283) — the
  # same layout `visible_panels` renders from, asked one key at a time by the documents that ride
  # beside the page: the feed (build_log, releases), the bundle manifest (attachments, bom) and the
  # BOM CSV (bom). A panel the maker hid is hidden from those too, or it is one click away from the
  # page that hides it.
  def panel_visible?(key) = layout.visible?(key.to_s)

  private

  # THE ONE SECTION WALK, for `#sections` (the whole folder) and `#folder_sections` (one panel).
  # Depth-first, a dir before its children, dirs with no files of their own skipped — the order
  # both readers publish.
  #
  # FOLDER-RELATIVE NAMES: `dir.path` is the LIBRARY path ("Projects/desk-lamp/models/deep"),
  # which is the owner's filing, not the visitor's vocabulary — seen live on the dev server as a
  # column of "Projects/desk-lamp/…" headings. The caller says what to strip, which is the only
  # difference between the two: the project folder for `#sections`, the panel's own dir for
  # `#folder_sections`.
  def sections_under(dirs, prefix:)
    dirs.flat_map do |dir|
      (dir.files.any? ? [ [ dir.path.delete_prefix(prefix), dir.files ] ] : []) +
        sections_under(dir.children, prefix:)
    end
  end

  def flatten_dirs(dirs) = dirs.flat_map { |d| [ d ] + flatten_dirs(d.children) }
end
