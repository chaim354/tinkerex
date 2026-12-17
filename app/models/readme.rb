# A folder's README, read then rendered, for the repo card, the project page and the public page.
# Callers vary which rows to search and where a resolved relative link points. Two steps:
# `.source` finds, reads and parses the file, `.render` expands its live regions and renders the
# markdown; `.for` is both, for a caller with no ordering between them to respect.
#
# Reads through the port, never `File.read`, so it works on every backend and is not gated on
# `local_worktree?` (docs/invariants/git-editing.md).
#
# It must never take a page down. A missing README, an unmounted share, a bad encoding or a huge
# file degrades to nil or to a note in its own card; every other panel is untouched.
#
# `base_path` is the README's own directory as a full library path, the shape
# `Project::FolderListing#path_index` keys on. Relative hrefs are joined onto it, so a base that
# is not the README's real directory resolves nothing and links quietly become plain text.
#
# Subclassed rather than `Data.define(...) do ... end` because constants assigned in a block land
# lexically on the enclosing scope, not on this class; a class body makes them `Readme::CAP`.
class Readme < Data.define(:html, :note)
  # First match wins, so the order is the preference order. RepoCard::README_NAMES is this
  # constant, not a copy; do not give the card its own list back, or the two will drift.
  NAMES = %w[README.md README.markdown README.txt README readme.md Readme.md].freeze
  CAP = 64 * 1024 # what a card renders; a longer README is cut here with a note
  # What will be read at all. The port's `read` has no byte limit (on chunk_remote, a full WAN
  # stream), so CAP alone bounds nothing. A README past this is never read, and the card says so.
  READ_LIMIT = CAP * 4

  # Step one: find and read the README, capped, and parse its regions, rendering nothing. The
  # project page needs the image regions' node ids before its one thumbnail query and the HTML
  # after, which is why these are two calls. `text` is nil, and `note` says why, when not read.
  Source = Data.define(:row, :text, :note, :regions) do
    # Only the regions that will render (Live::MAX_REGIONS), so a README with many regions cannot
    # inflate the thumbnail query and its backfill budget.
    def image_node_ids = regions.first(Live::MAX_REGIONS).select(&:recognised?).filter_map(&:node_id)
  end

  # What "write a README" starts from. Short on purpose: a template a maker has to delete half of
  # is worse than a blank page. The headings name what the README cannot see on its own.
  #
  # `project.description` IS THE ONE WEB READER OF THAT COLUMN LEFT (2026-12-11, the README is the
  # description): the web neither shows nor edits it, but the v1 API and the desktop client still
  # write it, so a description written there becomes the first line of the README written here.
  def self.template_for(project)
    <<~MD
      # #{project.name}

      #{project.description.presence || "One line about what this is."}

      ## Files

      ## Log
    MD
  end

  # Which of `rows` (already in memory, so no query) is the README, or nil. `NAMES` is a preference
  # order, so this is a rule; Project::Publication#readme_row asks it too rather than re-spelling it.
  def self.row_in(rows)
    NAMES.filter_map { |name| rows.find { |r| r.node.name == name } }.first
  end

  # Where a picture in the maker's own README loads from. The maker's `link` is the file's page,
  # right for a link and wrong for an `<img>`, which would draw broken; a picture takes the blob
  # route instead.
  MAKER_IMAGE_LINK = ->(id) { Rails.application.routes.url_helpers.blob_file_path(id) }

  # The maker's page link implies the maker's picture link; any other link (the public byte url)
  # already serves a picture, so nil. Identity, not equality: maker callers pass this exact object.
  def self.default_image_link(link) = link.equal?(RepoCard::DEFAULT_LINK) ? MAKER_IMAGE_LINK : nil

  # Markdown under one folder, links resolved by `link` and pictures by `image_link` when given.
  # Public so a content block renders through the same arms as a README, not a copy of them.
  #
  # The image arm is applied after rendering, and only to a `src` this resolver handed out, never
  # to an href the author wrote. The pass parses the sanitised output and changes one attribute to
  # a path this app built; it adds no element, so it cannot reopen what sanitising closed.
  def self.render_markdown(text, base_path:, index:, link:, image_link: nil)
    issued = {}
    resolve = Markdown.folder_resolver(base_path, index) { |id| link.call(id).tap { |url| issued[url] = id } }
    html = Markdown.render(text, &resolve)
    return html if image_link.nil? || issued.empty?

    fragment = Nokogiri::HTML5.fragment(html)
    pictures = fragment.css("img[src]").select { |img| issued.key?(img["src"]) }
    return html if pictures.empty?

    # nil from the arm drops the picture: an <img> with a blank src is broken and fetches the page
    # itself.
    pictures.each do |img|
      url = image_link.call(issued.fetch(img["src"]))
      url ? img["src"] = url : img.remove
    end
    fragment.to_html.html_safe # sanitised by Markdown.render; only a src changed since
  end

  def self.source(user:, rows:)
    row = row_in(rows)
    return nil if row.nil?
    if row.node.size.to_i > READ_LIMIT
      return Source.new(row:, text: nil, regions: [],
                        note: "README too large to show here (#{row.node.size.to_i / 1024} KB); open the file instead.")
    end

    bytes = FileLayer.current.read(user, node_id: row.node_id)
    truncated = bytes.bytesize > CAP
    # `.scrub`: the cap can split a character, and a NAS file need not be valid UTF-8. This must
    # degrade to a replacement character, never raise a 500 for the whole page.
    text = (truncated ? bytes.byteslice(0, CAP) : bytes).dup.force_encoding(Encoding::UTF_8).scrub
    Source.new(row:, text:, regions: Live.regions(text),
               note: (truncated ? "Showing the first #{CAP / 1024} KB of this README." : nil))
  # Two arms, one note. An unreachable store sets the layout's outage banner; a missing README
  # does not.
  rescue FileLayer::FetchError
    Current.library_unreachable = true
    Source.new(row:, text: nil, regions: [], note: "README unavailable.")
  rescue FileLayer::NotFound
    Source.new(row:, text: nil, regions: [], note: "README unavailable.")
  end

  # Step two: expand the live regions against `context` (nil: the markers go and the saved bodies
  # stay) and render the markdown through the one folder resolver.
  def self.render(source, base_path:, index:, link:, image_link: default_image_link(link), context: nil)
    return new(html: nil, note: source.note) if source.text.nil?

    text = Live.expand(source.text, context:, mode: :page)
    new(html: render_markdown(text, base_path:, index:, link:, image_link:), note: source.note)
  end

  def self.for(user:, rows:, base_path:, listing:, link:, image_link: default_image_link(link), context: nil)
    source = source(user:, rows:)
    return nil if source.nil?

    render(source, base_path:, index: listing.path_index, link:, image_link:, context:)
  end
end
