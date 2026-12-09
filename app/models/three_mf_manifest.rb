require "zip"

# What a slicer said about a 3MF that the format itself does not carry, handed to the browser as
# data because the viewer's importer (three.js's 3MFLoader via Online3DViewer) cannot know it:
# Bambu Studio and PrusaSlicer keep filament colours and per-object extruders in their own
# Metadata/*.config files, and three's loader ignores the model's declared `unit`.
#
# The answer is ordered the way the engine imports: one colour per leaf mesh, in `<build><item>`
# order with components resolved depth-first. The browser matches by that index, never by name
# (Bambu's `<object>` has no `name`). Resource order is not build order, so walking `<resources>`
# paints the wrong parts. A count mismatch on the client applies nothing: a wrong colour on the
# wrong part is worse than grey.
#
# One bounded port read, cached by content token, nil included (GerberArchive's shape): judged on
# the catalog's `size` first (an unknown size is refused), never opened past READ_LIMIT. A store
# that did not answer is never cached; that nil belongs to one request, not the content (`for`).
#
# Not handled on purpose: painted triangles (Bambu `paint_color`, PrusaSlicer
# `slic3rpe:mmu_segmentation`) and PrusaSlicer per-volume extruders. Both are triangle ranges of one
# mesh and need a per-triangle parse. A Bambu "part" is a whole mesh, so its extruder is honoured.
#
# Every failure collapses to nil, because every caller answers them all the same way (no colours,
# factor 1). Rescues name specific classes, never a bare rescue: a bug here must stay loud.
class ThreeMfManifest
  Manifest = Data.define(:unit_factor, :colors)

  # One imported mesh. `item_object_id` is the object the build item named (what a slicer's config
  # keys on); `mesh_object_id` is the object holding the mesh inside `path` (what a Bambu
  # `<part id>` names). In a Bambu project they always differ, so do not collapse them. Not
  # spelled `object_id`: a Data member of that name overrides `Object#object_id`.
  Leaf = Data.define(:item_object_id, :mesh_object_id, :path)

  EXT = "3mf".freeze
  # Well past any real slicer project; past it, each page view would stream that much off the
  # user's store.
  READ_LIMIT = 64 * 1024 * 1024
  CACHE_TTL = 30.days
  # Bumped so nils written during outages under the old namespace stop being served.
  CACHE_NAMESPACE = "threemf-manifest-v2".freeze

  # The 3MF core spec's unit vocabulary, to millimetres. Absent or unknown -> 1 (the spec's
  # default).
  UNIT_TO_MM = {
    "micron" => 0.001, "millimeter" => 1.0, "centimeter" => 10.0,
    "inch" => 25.4, "foot" => 304.8, "meter" => 1000.0
  }.freeze

  ROOT_MODEL = "3D/3dmodel.model".freeze
  # `p:path` is in the production extension's namespace. Looked up with the namespace and by bare
  # name, because a producer may bind the prefix to anything.
  PRODUCTION_NS = "http://schemas.microsoft.com/3dmanufacturing/production/2015/06".freeze
  # Only has to refuse a cycle; real files nest one level.
  MAX_DEPTH = 16
  # Objects visited across one whole walk: bounds work, where MAX_DEPTH bounds only nesting.
  MAX_STEPS = 10_000

  def self.threemf?(name) = File.extname(name.to_s).downcase.delete(".") == EXT

  # nil unless this node is a 3MF we could read something from. `user` is whose library is read,
  # which on a public page is the project's owner, so the size bound must hold before any read.
  #
  # The cache token is the port's `content_token` read off the catalog columns, saving a `stat`
  # call per page view.
  #
  # The port's failures are rescued outside the fetch: a rescue inside would write nil into the
  # cache and cost the file its colours for CACHE_TTL. An unreachable store sets the layout's
  # banner flag; a missing file does not.
  def self.for(user:, node:)
    return nil unless threemf?(node.name)
    return nil if node.size.nil? || node.size > READ_LIMIT

    token = node.content_hash.presence || node.current_version_id.presence
    Rails.cache.fetch([ CACHE_NAMESPACE, node.node_id, token ], expires_in: CACHE_TTL) do
      manifest_from(FileLayer.current.read(user, node_id: node.node_id))
    end
  rescue FileLayer::FetchError
    Current.library_unreachable = true
    nil
  rescue FileLayer::NotFound
    nil
  end

  # Public and pure so tests can hand it bytes; `for` is the cached, port-reading door.
  def self.manifest_from(bytes)
    zip = open_zip(bytes) or return nil
    root = xml(zip, ROOT_MODEL)
    return nil unless root && root.name == "model"

    factor = UNIT_TO_MM.fetch(root["unit"].to_s.downcase, 1.0)
    leaves = leaf_meshes(zip, root)
    colors = Slicer.for(zip)&.colors_for(leaves) || Array.new(leaves.size)
    Manifest.new(unit_factor: factor, colors:)
  rescue Nokogiri::XML::SyntaxError
    nil
  end

  # A rescue of its own, narrow in scope and wide in classes. Wrapping only the gem's call keeps
  # this class's own bugs loud. Not the block form: `open_buffer` discards the block's value and
  # returns a re-serialised buffer. Empty bytes are refused first (`open_buffer` raises TypeError
  # on them). On a truncated central directory rubyzip raises NoMethodError or ArgumentError, not
  # Zip::Error.
  def self.open_zip(bytes)
    return nil if bytes.nil? || bytes.empty?

    Zip::File.open_buffer(StringIO.new(bytes.b))
  rescue Zip::Error, TypeError, NoMethodError, ArgumentError
    nil
  end

  # --- the walk ----------------------------------------------------------------

  # The build is the order, not the resource list. Every leaf carries the id of the item that
  # reached it, because that is the id a slicer's config keys on.
  def self.leaf_meshes(zip, root)
    parts = { ROOT_MODEL => index_objects(root) }
    build = child(root, "build")
    return [] if build.nil?

    budget = { steps: MAX_STEPS }
    elements(build, "item").flat_map do |item|
      id = item["objectid"].to_s
      walk(zip, parts, ROOT_MODEL, id, id, 0, budget)
    end
  end

  # An object holding a `<mesh>` is one imported mesh; one holding `<components>` is every
  # component's, in order, each resolved in the part file its `p:path` names. A component naming a
  # missing part file emits nothing (three's loader fails such an import anyway).
  #
  # A leaf requires `<mesh>`, not merely "no components": an object with neither would count as a
  # mesh the importer never made and the client's count check would refuse all colours.
  #
  # Bounded twice, because a depth limit alone does not bound the work: a self-referencing object
  # with three components is 3^16 walks, and a diamond graph fans out without repeating an
  # ancestor. `budget` caps total steps; past it the list comes back short and the client refuses
  # the colours. Sharing between branches stays legal: a Bambu project names one part from several
  # items, and each is its own mesh.
  def self.walk(zip, parts, path, object_id, item_object_id, depth, budget)
    return [] if depth > MAX_DEPTH
    return [] if (budget[:steps] -= 1).negative?

    object = objects_in(zip, parts, path)&.[](object_id.to_s)
    return [] if object.nil?
    return [ Leaf.new(item_object_id:, mesh_object_id: object_id.to_s, path:) ] if child(object, "mesh")

    components = child(object, "components")
    return [] if components.nil?

    elements(components, "component").flat_map do |component|
      walk(zip, parts, component_path(component) || path, component["objectid"], item_object_id, depth + 1, budget)
    end
  end

  # Parsed once per part file per manifest: a Bambu project names the same multi-megabyte part from
  # every component. An absent part file memoises nil.
  def self.objects_in(zip, parts, path)
    return parts[path] if parts.key?(path)

    root = xml(zip, path)
    parts[path] = root && root.name == "model" ? index_objects(root) : nil
  end

  def self.index_objects(root)
    resources = child(root, "resources")
    return {} if resources.nil?

    elements(resources, "object").each_with_object({}) do |object, map|
      map[object["id"].to_s] = object if object["id"].present?
    end
  end

  def self.component_path(component)
    raw = component.attribute_with_ns("path", PRODUCTION_NS)&.value || component["path"]
    return nil if raw.blank?

    raw.delete_prefix("/")
  end

  # --- reading the parts -------------------------------------------------------

  # Strict, so a malformed document raises rather than being "recovered" into a tree missing
  # objects, which would answer a plausible, wrong colour list. `name` is the local name, so no
  # namespace revision matters.
  def self.xml(zip, path)
    entry = zip.find_entry(path)
    return nil if entry.nil?

    Nokogiri::XML(entry.get_input_stream.read) { |config| config.strict }.root
  end

  def self.child(node, name) = node&.element_children&.find { |e| e.name == name }

  def self.elements(node, name) = node.element_children.select { |e| e.name == name }

  # Direct children only: a Bambu `<object>` holds its parts' extruder metadata too, and a
  # descendant search would return the first part's for the object.
  def self.metadata_value(node, key)
    return nil if node.nil?

    elements(node, "metadata").find { |e| e["key"] == key }&.[]("value").presence
  end

  def self.child_by_id(node, name, id)
    return nil if node.nil?

    elements(node, name).find { |e| e["id"].to_s == id }
  end

  # A slicer's own config: `<config><object id="N">…</object>…</config>`, indexed by object id.
  def self.config_objects(zip, path)
    root = xml(zip, path)
    return {} if root.nil?

    elements(root, "object").each_with_object({}) do |object, map|
      map[object["id"].to_s] = object if object["id"].present?
    end
  end

  # An extruder is 1-based and `0` must not become index -1: Bambu writes `extruder="0"` on a part
  # that inherits, and `list[-1]` is a plausible, wrong colour. Out of range is nil too.
  def self.nth_colour(list, number)
    return nil if number.blank?

    index = number.to_i - 1
    return nil if index.negative?

    normalize_hex(list[index])
  end

  # `#RRGGBB` or `#RRGGBBAA` (Bambu carries alpha); the alpha is dropped, since an eight-digit CSS
  # colour is not the one the maker chose. Anything else is dropped rather than guessed at.
  def self.normalize_hex(value)
    hex = value.to_s.strip.delete_prefix("#")
    return nil unless /\A\h{6}(\h{2})?\z/.match?(hex)

    "##{hex[0, 6].upcase}"
  end

  # --- the two slicers ---------------------------------------------------------

  # Which slicer wrote this, decided by the config file each one leaves behind.
  module Slicer
    def self.for(zip)
      return Bambu.new(zip) if zip.find_entry(Bambu::CONFIG)
      return Prusa.new(zip) if zip.find_entry(Prusa::CONFIG)

      nil
    end
  end

  # Bambu Studio. `model_settings.config`'s `<object id>` is the root object a build item names;
  # its `<part id>` is the leaf object inside the part file. A part's own extruder wins over the
  # object's (that is how one object's lettering prints in a second filament).
  class Bambu
    CONFIG = "Metadata/model_settings.config".freeze
    SETTINGS = "Metadata/project_settings.config".freeze

    def initialize(zip)
      @objects = ThreeMfManifest.config_objects(zip, CONFIG)
      @filaments = filaments(zip)
    end

    def colors_for(leaves)
      leaves.map { |leaf| ThreeMfManifest.nth_colour(@filaments, extruder(leaf)) }
    end

    private

    # The part's extruder wins wherever it is written, including `extruder="0"`, which answers no
    # colour: an override we do not understand leaves the engine's material rather than guessing.
    def extruder(leaf)
      object = @objects[leaf.item_object_id]
      return nil if object.nil?

      part = ThreeMfManifest.child_by_id(object, "part", leaf.mesh_object_id)
      ThreeMfManifest.metadata_value(part, "extruder") ||
        ThreeMfManifest.metadata_value(object, "extruder")
    end

    def filaments(zip)
      entry = zip.find_entry(SETTINGS)
      return [] if entry.nil?

      doc = JSON.parse(entry.get_input_stream.read)
      doc.is_a?(Hash) ? Array(doc["filament_colour"]) : []
    rescue JSON::ParserError
      []
    end
  end

  # PrusaSlicer. `Slic3r_PE_model.config` carries an extruder per object; the palette is a
  # `; extruder_colour = #A;#B` line in `Slic3r_PE.config`. Per-volume extruders are deliberately
  # not read (a volume is a triangle range of one mesh).
  class Prusa
    CONFIG = "Metadata/Slic3r_PE_model.config".freeze
    SETTINGS = "Metadata/Slic3r_PE.config".freeze
    # Two keys, in this order, and the second is not redundant: the printer profile's
    # `extruder_colour` is usually blank, and `filament_colour` is the one a maker sets. The
    # fallback is per slot, not per file, since a project may set each for different extruders.
    # Not checked against a real PrusaSlicer export, only a fixture.
    COLOUR_KEYS = %w[extruder_colour filament_colour].freeze

    def initialize(zip)
      @objects = ThreeMfManifest.config_objects(zip, CONFIG)
      @colours = extruder_colours(zip)
    end

    def colors_for(leaves)
      leaves.map do |leaf|
        object = @objects[leaf.item_object_id]
        ThreeMfManifest.nth_colour(@colours, object && ThreeMfManifest.metadata_value(object, "extruder"))
      end
    end

    private

    def extruder_colours(zip)
      entry = zip.find_entry(SETTINGS)
      return [] if entry.nil?

      text = entry.get_input_stream.read
      lists = COLOUR_KEYS.map { |key| colour_list(text, key) }
      Array.new(lists.map(&:size).max.to_i) { |i| lists.filter_map { |list| list[i] }.first }
    end

    # Split with -1 so a blank keeps its slot: in `#FF0000;;#0000FF` extruder 2 has no colour,
    # rather than extruder 3 shifting into its place.
    def colour_list(text, key)
      pattern = /^;\s*#{key}\s*=\s*(.*)$/
      line = text.each_line.find { |l| pattern.match?(l) }
      return [] if line.nil?

      line[pattern, 1].to_s.split(";", -1).map { |c| c.strip.presence }
    end
  end
end
