# The one grammar of a page layout. Three forms of one thing meet here and nowhere else: the draft
# the browser holds (keys), the YAML a maker copies and pastes (folder names, never node ids), and
# the six-map column the layout reads back. The browser never parses or emits YAML.
#
# Apply merges, it does not replace: listed entries take the order and attributes given, missing
# attributes keep the draft's values, and panels the text does not mention keep their settings in
# their current relative order, so a layout shared from a smaller project hides nothing here.
#
# Errors block, notes inform, and a misspelling is an error: the format is typed by hand, and a
# silently ignored `hiden: true` is a line that does nothing.
#
# An entry is a panel, a folder, a block or a tab. A block carries content (its text, link or
# picture), so the draft and the YAML are the whole of what Save writes. A saved block carries
# `id:` (ProjectBlock#key, never a row id): a known id updates that block, an unknown one creates
# a block, so a layout pasted from another project brings its blocks rather than renaming these.
#
# A tab (`- tab: Build` with an `id:`) resolves by id, then by name ignoring case, then is
# created: a tab's name is its identity to a person. A tab entry naming width, hidden, view or
# intro is an error. `kind` alone does not mean "a block"; readers ask for a block kind by name,
# so a separator is never written as a row.
#
# A `page` mapping holds the cover. A cover and an image block name a node id in the draft and a
# path under the project folder in the YAML, like folders: a node id is not shareable. It held the
# description too, until the README became the description (2026-12-11): a pasted `description`
# is skipped with a note (RETIRED_PAGE_KEYS), never an error.
#
# Three outputs feed Save: #column (the six maps), #blocks_from (attributes per block) and
# #page_from (the cover node id).
#
# Pure: touches no row and no port, so every rule runs identically on the three backends. Psych's
# `safe_load` with no permitted classes and a 16 KB cap is the whole parsing surface.
class Project::LayoutDocument
  VERSION = 1
  MAX_BYTES = 16 * 1024
  ATTRIBUTES = %w[title intro width view hidden].freeze
  # A block takes the arrangement attributes and its own kind's fields, nothing else: `title` on a
  # link is its label, `view` on a block is an error, and the sets stay separate so a misspelling
  # inside a block is still caught by name.
  BLOCK_COMMON = %w[width hidden].freeze
  BLOCK_FIELDS = { "text" => %w[heading body], "link" => %w[url title line], "image" => %w[file caption],
                   "file" => %w[file heading] }.freeze
  PAGE_KEYS = %w[cover].freeze
  # Page keys that left, and what a layout still naming one is told: the same rule as
  # RETIRED_PANELS, because layout text this app once exported carries `description`.
  RETIRED_PAGE_KEYS = { "description" => "The description is the README now; that key was skipped." }.freeze
  # Panels that left the page, and what a layout still naming one is told. An unknown panel is an
  # error, which would block Apply on YAML this app once wrote itself, so a retired key is skipped
  # with a note instead. A misspelling is still an error.
  RETIRED_PANELS = { "publish" => "Publishing has its own tab now; that entry was skipped." }.freeze
  COVER_OUTSIDE_NOTE = "# cover: set from a file outside the project folder; the picker cannot name it".freeze
  IMAGE_OUTSIDE_NOTE = "# image block %s: its picture is outside the project folder or gone; left out of this text".freeze
  FILE_OUTSIDE_NOTE = "# file block %s: its file is outside the project folder or gone; left out of this text".freeze

  Result = Data.define(:draft, :notes, :errors) do
    def ok? = errors.empty?
  end

  # Three parts sharing this object's maps: Export (the YAML out), Merge (the two doors in and the
  # merge they share) and Save (what Save writes). This file keeps the draft.
  include Export
  include Merge
  include Save

  # blocks: the project's ProjectBlock rows (read, never written); images: { node_id => path
  # relative to the project folder } for the folder's images, what an image block or the cover may
  # name; files: the same for every file, what a file block may name; page: the cover node id as
  # the row holds it.
  def initialize(layout, folder_names, blocks: [], images: {}, files: {}, page: {})
    @layout = layout
    @names = folder_names.to_h { |id, name| [ id.to_s, name.to_s ] }
    @blocks = blocks.to_h { |b| [ Project::Kind.block_key(b.key), b ] }
    @images = images.to_h { |id, path| [ id.to_s, path.to_s ] }
    @paths = @images.invert
    @files = files.to_h { |id, path| [ id.to_s, path.to_s ] }
    @file_paths = @files.invert
    @page = { "cover" => page["cover"].presence }
  end

  # --- the draft ---------------------------------------------------------------------------

  def draft
    { "layout" => VERSION, "page" => @page.dup, "panels" => @layout.order.map { |key| entry(key) } }
  end

  private

  def entry(key)
    return { "key" => key, "kind" => "tab", "name" => @layout.tab_name_for(key) } if @layout.tab?(key)

    e = { "key" => key, "hidden" => @layout.hidden?(key), "width" => @layout.width_for(key) }
    if @layout.block?(key)
      # The row is the content's one source; the layout column holds only a block's place. `&.`
      # throughout because a block deleted between the two reads leaves a key with no row, which
      # must render as an empty entry rather than a 500.
      row = @blocks[key]
      e["kind"] = @layout.block_kind(key)
      case e["kind"]
      when "text"
        e["heading"] = row.heading if row&.heading.present?
        e["body"] = row.body if row&.body.present?
      when "link"
        e["url"] = row&.url
        e["title"] = row&.heading
        e["line"] = row.line if row&.line.present?
      when "image"
        e["file"] = row&.node_id
        e["caption"] = row.caption if row&.caption.present?
      when "file"
        e["file"] = row&.node_id
        e["heading"] = row.heading if row&.heading.present?
      end
      return e.compact
    end
    e["view"] = @layout.view_for(key) if Project::Kind.offered_views(key).any?
    e["title"] = @layout.titles[key] if @layout.titles[key]
    e["intro"] = @layout.intros[key] if @layout.intros[key]
    e
  end

  def new_key?(key) = key.to_s.match?(/\A(?:block|tab):new-/)
end
