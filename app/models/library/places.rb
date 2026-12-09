# The Laser, CNC and Design places: Library views under the sidebar's Places, each a gallery of
# every file of its kind in the whole library (Files::PlacesController).
#
# A place is a set of roles, and its extensions are derived from FileAttachment::ROLE_BY_EXT, never
# listed here (§14d: add an extension in ROLE_BY_EXT only).
#
# The grouping matches Project::Folders::ROLE_FOLDERS (`laser/`, `cnc/`, `design/`), but a place
# names roles rather than reading folder names: those folders are only the seed of each user's
# renamable filing map, and a place must not change because someone renamed a folder.
# file_places_test.rb pins the agreement with the seed.
module Library::Places
  # `noun` is what one file is called on the page ("3 laser files"), cased as the place is: CNC
  # stays capitals. `holds` opens the empty state's sentence: what lands in the place.
  Place = Data.define(:key, :label, :noun, :roles, :exts, :holds) do
    def to_param = key
  end

  def self.place(key, label, noun, roles, holds)
    exts = FileAttachment::ROLE_BY_EXT.filter_map { |ext, role| ext if roles.include?(role) }
    Place.new(key:, label:, noun:, roles: roles.freeze, exts: exts.freeze, holds:)
  end
  private_class_method :place

  # In the sidebar's order.
  ALL = [
    place("laser", "Laser", "laser file", %w[laser], "LightBurn projects"),
    place("cnc", "CNC", "CNC file", %w[gcode cnc_design], "G-code and MillMage projects"),
    place("design", "Design", "design file", %w[vector], "Vector drawings")
  ].freeze

  KEYS = ALL.map(&:key).freeze

  # nil for anything that is not a place's key: a String from a route segment, or not.
  def self.find(key) = ALL.find { |place| place.key == key }
end
