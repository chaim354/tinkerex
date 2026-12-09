# THE ONE GRAMMAR OF A PAGE LAYOUT (2026-09-09, the page editor; spec §4 and decision 2). Three
# forms of one thing meet here and nowhere else: the DRAFT the browser holds (keys), the YAML a
# maker copies and pastes (folder NAMES, never node ids), and the six-map COLUMN the layout
# reads back. The browser never parses or emits YAML; it posts a draft and receives text, or
# posts text and receives a draft with notes and errors.
#
# APPLY MERGES, IT DOES NOT REPLACE (spec decision 3): listed entries take the order and the
# attributes given, an attribute not given keeps the draft's current value, and the panels of
# this project the text does not mention keep their settings and follow in their current
# relative order — so a layout shared from a smaller project hides nothing here.
#
# ERRORS BLOCK, NOTES INFORM, AND A MISSPELLING IS AN ERROR (decision 5): the format is typed by
# hand, and a silently ignored `hiden: true` is how a hand-typed line does nothing for a week.
#
# AN ENTRY IS A PANEL, A FOLDER OR A BLOCK (2026-09-09, content blocks; spec §5), and the third
# is the one that carries CONTENT rather than only an arrangement: a block entry holds the text,
# the link or the picture itself, so the draft and the YAML are the whole of what Save writes. In
# the YAML the discriminator is exactly one of `panel:`, `folder:` and `block:`; a saved block
# also carries `id:` (ProjectBlock#key, never a row id), which is what lets a pasted
# layout UPDATE the block it came from while an unknown id CREATES one — a layout pasted from
# another project brings its blocks with it rather than renaming this project's.
#
# A TAB IS THE FOURTH KIND OF ENTRY (2026-09-09, tabs; spec §4), and the lightest: `- tab: Build`
# with an `id:` in the YAML, `{ key, kind: "tab", name }` in the draft, nothing else on either.
# Apply resolves a tab by id, then by NAME ignoring case, then creates one — a tab's name is its
# identity to a person, so a layout pasted from another project maps Build onto Build rather than
# making a second one (decision 4). A tab has no width, hidden, view or intro; a tab entry naming
# one is an error, not a note. `kind` NO LONGER MEANS "a block": every reader of it here asks for
# a block kind by name (#blocks_from, the block cap) so a separator is never written as a row.
#
# A `page` MAPPING sits beside `panels`: the project's description and its cover. A cover and an
# image block name a node id in the draft and a PATH UNDER THE PROJECT FOLDER in the YAML, which
# is the same rule folders follow (`images:`, the map the caller supplies) — a node id is not
# shareable and means nothing in another project.
#
# THREE OUTPUTS FEED SAVE, one door each: #column (the six maps the layout reads back), #blocks_from
# (a row's worth of attributes per block) and #page_from (the description and the cover node id).
#
# PURE: takes a Layout, a { node_id => name } map, the block ROWS (read, never written) and a
# { node_id => path } map, touches no row and no port, so every rule runs identically on the
# three backend legs. Psych's `safe_load` with no permitted classes and a 16 KB cap is the whole
# of the parsing surface.
class Project::LayoutDocument
  VERSION = 1
  MAX_BYTES = 16 * 1024
  ATTRIBUTES = %w[title intro width view hidden].freeze
  # A BLOCK TAKES THE ARRANGEMENT ATTRIBUTES AND ITS OWN KIND'S FIELDS, AND NOTHING ELSE: `title`
  # on a link is the link's label, `view` on a block is an error, and the two sets are separate
  # so a misspelling inside a block is still caught by name (spec decision 5).
  BLOCK_COMMON = %w[width hidden].freeze
  BLOCK_FIELDS = { "text" => %w[heading body], "link" => %w[url title line], "image" => %w[file caption],
                   "file" => %w[file heading] }.freeze
  PAGE_KEYS = %w[description cover].freeze
  # PANELS THAT LEFT THE PAGE, AND WHAT A LAYOUT THAT STILL NAMES ONE IS TOLD (2026-10-26, the edit
  # area; spec 2026-10-26-project-edit-area §4). Publish became the Publishing tab, so a YAML copied
  # out of the editor before then lists `panel: publish` — and an unknown panel is an ERROR, which
  # would block Apply on a layout this app wrote itself. A retired key is skipped with a NOTE on
  # both paths instead: a misspelling is still an error, because a misspelling was never a panel.
  RETIRED_PANELS = { "publish" => "Publishing has its own tab now; that entry was skipped." }.freeze
  COVER_OUTSIDE_NOTE = "# cover: set from a file outside the project folder; the picker cannot name it".freeze
  IMAGE_OUTSIDE_NOTE = "# image block %s: its picture is outside the project folder or gone; left out of this text".freeze
  FILE_OUTSIDE_NOTE = "# file block %s: its file is outside the project folder or gone; left out of this text".freeze

  Result = Data.define(:draft, :notes, :errors) do
    def ok? = errors.empty?
  end

  # THREE PARTS, ONE JOB EACH, sharing this object's maps: Export (the YAML out), Merge (the two
  # doors in and the merge they share) and Save (what Save writes). This file keeps the draft.
  include Export
  include Merge
  include Save

  # blocks: the project's ProjectBlock rows (anything answering key/kind/heading/body/url/
  # line/caption/node_id); images: { node_id => path relative to the project folder } for the
  # folder's image files — what an image block or the cover may name; files: the same map for
  # EVERY file in the folder — what a file block may name (2026-11-19, embedded files); page: the
  # description and the cover node id as the row holds them.
  def initialize(layout, folder_names, blocks: [], images: {}, files: {}, page: {})
    @layout = layout
    @names = folder_names.to_h { |id, name| [ id.to_s, name.to_s ] }
    @blocks = blocks.to_h { |b| [ Project::Kind.block_key(b.key), b ] }
    @images = images.to_h { |id, path| [ id.to_s, path.to_s ] }
    @paths = @images.invert
    @files = files.to_h { |id, path| [ id.to_s, path.to_s ] }
    @file_paths = @files.invert
    @page = { "description" => page["description"].presence, "cover" => page["cover"].presence }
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
      # THE ROW IS THE CONTENT'S ONE SOURCE: the layout column holds a block's PLACE, never its
      # text. `&.` throughout because the layout and the rows are two reads — a block deleted
      # between them leaves a key with no row, which renders as an empty entry rather than a 500.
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
