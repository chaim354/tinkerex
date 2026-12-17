# The one grammar of a page layout. Three forms of one thing meet here and nowhere else: the draft
# the browser holds (keys), the YAML a maker copies and pastes, and the five-map column the layout
# reads back. The browser never parses or emits YAML.
#
# Apply merges, it does not replace: listed entries take the order and attributes given, missing
# attributes keep the draft's values, and panels the text does not mention keep their settings in
# their current relative order, so a layout shared from a smaller project hides nothing here.
#
# Errors block, notes inform, and a misspelling is an error: the format is typed by hand, and a
# silently ignored `hiden: true` is a line that does nothing.
#
# An entry is a panel or a tab. Content blocks and folders were two more kinds of entry until they
# left the layout: an entry naming `block:` or `folder:` is skipped with a note
# (RETIRED_BLOCK_NOTE, RETIRED_FOLDER_NOTE), never an error, because layout text this app once
# exported carries them.
#
# A tab (`- tab: Build` with an `id:`) resolves by id, then by name ignoring case, then is
# created: a tab's name is its identity to a person. A tab entry naming width, hidden or intro is
# an error. An entry with a `kind` is a tab, never a panel, so a separator takes no
# panel override.
#
# A `page` mapping holds the cover. A cover names a node id in the draft and a path under the
# project folder in the YAML: a node id is not shareable. It held the description
# too, until the README became the description (2026-12-11): a pasted `description` is skipped
# with a note (RETIRED_PAGE_KEYS), never an error.
#
# Two outputs feed Save: #column (the five maps) and #page_from (the cover node id).
#
# Pure: touches no row and no port, so every rule runs identically on the three backends. Psych's
# `safe_load` with no permitted classes and a 16 KB cap is the whole parsing surface.
class Project::LayoutDocument
  VERSION = 1
  MAX_BYTES = 16 * 1024
  ATTRIBUTES = %w[title intro width hidden].freeze
  # Entry attributes that left, and what pasted text still naming one is told, once: the same rule
  # as RETIRED_PANELS, because layout text this app once exported carries `view:`. A draft entry
  # carrying one is accepted and the key ignored, without a note.
  RETIRED_ATTRIBUTES = { "view" => "Panels have no views now; that setting was skipped." }.freeze
  PAGE_KEYS = %w[cover].freeze
  # Page keys that left, and what a layout still naming one is told: the same rule as
  # RETIRED_PANELS, because layout text this app once exported carries `description`.
  RETIRED_PAGE_KEYS = { "description" => "The description is the README now; that key was skipped." }.freeze
  # Panels that left the page, and what a layout still naming one is told. An unknown panel is an
  # error, which would block Apply on YAML this app once wrote itself, so a retired key is skipped
  # with a note instead. A misspelling is still an error.
  RETIRED_PANELS = {
    "publish" => "Publishing has its own tab now; that entry was skipped.",
    "photos" => "The Photos panel was removed; that entry was skipped.",
    "models" => "The 3D models panel was removed; that entry was skipped.",
    "schematics" => "The Schematics panel was removed; that entry was skipped."
  }.freeze
  # Content blocks left the page (2026-12-11). An entry naming one, `- block:` in the YAML or a
  # `block:` key in a draft, is skipped with this note, once, by RETIRED_PANELS' rule.
  RETIRED_BLOCK_PREFIX = "block:".freeze
  RETIRED_BLOCK_NOTE = "Content blocks were removed; that entry was skipped.".freeze
  # Folders are rows of the Files section, not panels. An entry naming one, `- folder:` in the YAML
  # or a `folder:` key in a draft, is skipped with this note, once, by the same rule.
  RETIRED_FOLDER_PREFIX = "folder:".freeze
  RETIRED_FOLDER_NOTE = "Folders are rows in Files now; that entry was skipped.".freeze
  COVER_OUTSIDE_NOTE = "# cover: set from a file outside the project folder; the picker cannot name it".freeze

  Result = Data.define(:draft, :notes, :errors) do
    def ok? = errors.empty?
  end

  # Three parts sharing this object's maps: Export (the YAML out), Merge (the two doors in and the
  # merge they share) and Save (what Save writes). This file keeps the draft.
  include Export
  include Merge
  include Save

  # images: { node_id => path relative to the project folder } for the folder's images, what the
  # cover may name; page: the cover node id as the row holds it.
  def initialize(layout, images: {}, page: {})
    @layout = layout
    @images = images.to_h { |id, path| [ id.to_s, path.to_s ] }
    @paths = @images.invert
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
    e["title"] = @layout.titles[key] if @layout.titles[key]
    e["intro"] = @layout.intros[key] if @layout.intros[key]
    e
  end

  def new_key?(key) = key.to_s.match?(/\Atab:new-/)
end
