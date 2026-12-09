# A Markdown file, rendered for its own page's Rendered view. When this has no html to give, the
# page shows the source view alone.
#
# The same renderer and link arms as the project's README panel (Readme.render_markdown), so a
# relative link opens that file's page, an image loads its bytes, and raw HTML is stripped by
# Markdown's one sanitising pass. Nothing here renders Markdown itself.
#
# One port read, of the file the page is about, which is what makes it allowed on a GET: §2 and
# §14a forbid a catalog pull in a read path, not this. Bounded by LIMIT on the catalog's size
# before anything is read. Nothing here touches the changelog or refreshes the mirror.
#
# It must never take the page down: an unreachable store answers `problem: :unreachable` (and
# raises the banner), an over-cap file `problem: :too_large` without a read, and a file gone
# between stat and read answers nil.
class MarkdownFile < Data.define(:html, :problem)
  # The port's `read` takes no byte limit, so the catalog's size is the gate.
  LIMIT = Readme::READ_LIMIT

  # How far a relative link reaches: the file's own folder and the folders beneath it, breadth
  # first, as on the README panel. Folders come off the page's Library::Tree (no query); their
  # files are one capped query, so the cost is constant in folder size (page_query_budget_test.rb).
  # Past either cap a link renders as its own text.
  LINK_DIRS = 200
  LINK_ROWS = 2_000

  def self.for(user:, node:, size:, tree:)
    return new(html: nil, problem: :too_large) if size.to_i > LIMIT

    bytes = FileLayer.current.read(user, node_id: node.node_id)
    # The catalog can lag the store (a share file grown since the last scan), so the bytes are
    # measured too; nothing past the limit is parsed.
    return new(html: nil, problem: :too_large) if bytes.bytesize > LIMIT

    # A NAS file is not guaranteed to be valid UTF-8; degrade to a replacement character, never a
    # 500.
    text = bytes.dup.force_encoding(Encoding::UTF_8).scrub
    # `base` is the file's own folder as a full library path ("" at the root), the shape the index
    # keys on. A broken ancestor chain has no path, and then every relative link becomes its text
    # rather than a guess.
    base = tree.path_for(node.parent_node_id)
    index = base ? link_index(user, node.parent_node_id, tree) : {}
    # Live regions show their saved bodies, markers off: this page has no project to expand against.
    html = Readme.render_markdown(Readme::Live.expand(text, context: nil, mode: :page),
                                         base_path: base.to_s, index:,
                                         link: RepoCard::DEFAULT_LINK,
                                         image_link: Readme::MAKER_IMAGE_LINK)
    new(html:, problem: nil)
  # Two arms (Current): an unreachable store is an outage the banner names; a gone file is not.
  rescue FileLayer::FetchError
    Current.library_unreachable = true
    new(html: nil, problem: :unreachable)
  rescue FileLayer::NotFound
    nil
  end

  # Catalog path ("Projects/lamp/models/base.stl", or "base.stl" at the root) → node id, for every
  # live file in the folder and the folders beneath it, up to the two caps. `.git` is never walked
  # into: on chunk_remote its contents are mirrored, and nothing links into a repository's object
  # store. The first row for a path wins, which only matters for a corrupt catalog.
  def self.link_index(user, folder_id, tree)
    dirs = [ folder_id ]
    queue = [ folder_id ]
    # `until queue.empty?`, never `while (id = queue.shift)`: the library root's id is nil, so that
    # spelling would end before its first pass.
    until queue.empty? || dirs.size >= LINK_DIRS
      id = queue.shift
      tree.children_of(id).each do |child|
        next if Library::RepoMetadata.marker?(child.name)
        break if dirs.size >= LINK_DIRS

        dirs << child.node_id
        queue << child.node_id
      end
    end

    rows = user.nodes.present.where(kind: "file", parent_node_id: dirs).limit(LINK_ROWS)
               .pluck(:parent_node_id, :name, :node_id)
    rows.each_with_object({}) do |(parent, name, id), index|
      dir = tree.path_for(parent)
      next if dir.nil?

      index[[ dir.presence, name ].compact.join("/")] ||= id
    end
  end
  private_class_method :link_index
end
