module Maker
  # THE LASER, CNC AND DESIGN PLACES (2026-12-08): three Library views under the sidebar's Places,
  # beside 3D models, each a gallery of every file of its kind in the whole library
  # (Files::PlacesController). The owner's ask: "under places I want to add a laser and cnc place
  # and design".
  #
  # A PLACE IS A SET OF ROLES, AND ITS EXTENSIONS ARE DERIVED FROM Maker::FileAttachment::ROLE_BY_EXT,
  # never listed here. That is CLAUDE.md §14d's rule for every extension list in this app ("add an
  # extension in ROLE_BY_EXT only"): a format added to a role there joins its place with no second
  # edit, and a second copy here is how the two would drift (FilesHelper::EXT_FAMILIES and
  # ROLE_BY_EXT disagreed about .svg for months).
  #
  # THE GROUPING IS Maker::ProjectFolders::ROLE_FOLDERS' — `laser/`, `cnc/` (g-code AND MillMage's
  # `.mage`, two roles in one folder) and `design/` (the `vector` role: .svg, .dxf, .ai) — so a place
  # shows across the whole library what a project's folder of that name holds inside one project.
  # It names ROLES rather than reading the folder names back out of ROLE_FOLDERS, because those are
  # only the SEED of each user's filing map (Maker::FilingRule rows a user can rename); a role is the
  # fixed vocabulary, and a place must not change what it shows because someone renamed a folder.
  # `file_places_test.rb` pins the agreement with the seed, so the two cannot drift silently either.
  module FilePlaces
    # `noun` is what one file is called on the page ("3 laser files"), cased as the place is: CNC
    # stays capitals. `holds` opens the empty state's sentence: what lands in the place.
    Place = Data.define(:key, :label, :noun, :roles, :exts, :holds) do
      def to_param = key
    end

    def self.place(key, label, noun, roles, holds)
      exts = Maker::FileAttachment::ROLE_BY_EXT.filter_map { |ext, role| ext if roles.include?(role) }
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
end
