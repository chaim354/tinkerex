module Tinkerex
  # The marketing landing.
  #
  # On exactly when demo mode is: `/` shows it to a signed-out visitor only where DEMO_ACCOUNT_EMAIL
  # is set. A self-hosted box has nobody to pitch to, and the page's one action is the demo. Read
  # per request, never memoized, as Tinkerex::Demo is.
  #
  # The wall is rendered, never drawn: each tile is the app's own preview of one file in the demo
  # seed, through Previews::Registry as GeneratePreviewJob calls it, so a stranger sees what the
  # library draws and the demo holds the same files. `render_wall` refuses rather than skips (a
  # missing source, no renderer, an absent toolchain, a non-PNG), and writes nothing unless every
  # tile rendered: a wall with a hole, or a tile left from an older run, is the failure to fear.
  # `bin/rails "landing:wall"` is the door.
  module Landing
    Error = Class.new(StandardError)

    INSTALL_URL = "https://github.com/chaim354/tinkerex/blob/main/docs/INSTALL.md".freeze
    SOURCE_URL = "https://github.com/chaim354/tinkerex".freeze

    # A tile's PNG is named for its source file, `<name>-<ext>.png`, so six LightBurn files are six
    # tiles and not one overwritten six times.
    Tile = Data.define(:source, :alt) do
      def ext = File.extname(source).delete_prefix(".").downcase
      def asset = "landing/wall/#{File.basename(source, ".*").parameterize}-#{ext}.png"
    end

    # Twice the tile's largest displayed size (about 128px), so it stays sharp on a 2x screen.
    SIZE = 256

    SEED_DIR = Rails.root.join("db/seeds/demo").freeze
    OUT_DIR = Rails.root.join("app/assets/images/landing/wall").freeze

    # Twelve files from the `catan` project in the demo seed, a laser-cut board-game set.
    TILES = [
      Tile.new(source: "Projects/catan/laser/hex tiles.lbrn2",
               alt: "A LightBurn file: the hex tiles for every resource, each engraved with its own pattern"),
      Tile.new(source: "Projects/catan/laser/number tokens.lbrn2",
               alt: "A LightBurn file: the number tokens, 2 to 12, with their probability dots"),
      Tile.new(source: "Projects/catan/laser/longest road.lbrn2",
               alt: "A LightBurn file: three award cards, Longest Road, Largest Army and Longest Turn"),
      Tile.new(source: "Projects/catan/laser/ship token.lbrn2",
               alt: "A LightBurn file: the harbor tokens, 3:1 and 2:1, and the resource symbols"),
      Tile.new(source: "Projects/catan/laser/reference card.lbrn2",
               alt: "A LightBurn file: two building-cost reference cards and three harbor tokens"),
      Tile.new(source: "Projects/catan/laser/gamebox v7.lbrn2",
               alt: "A LightBurn file: the game box's finger-jointed panels, the lid engraved with the name"),
      Tile.new(source: "Projects/catan/design/tile.svg",
               alt: "An SVG file: the whole set in one drawing, the board of numbered hex tiles ringed by harbors, the cards below"),
      Tile.new(source: "Projects/catan/design/tile nesting v1.svg",
               alt: "An SVG file: a hexagonal tray with slots for the cards and wells for the tokens"),
      Tile.new(source: "Projects/catan/design/jig for pieces.dxf",
               alt: "A DXF file: a hexagonal jig that holds pieces while they are engraved"),
      Tile.new(source: "Projects/catan/cnc/desert+any.mage",
               alt: "A MillMage file: a hexagonal frame and its pieces, for the CNC"),
      Tile.new(source: "Projects/catan/models/robber.3mf",
               alt: "A 3MF file: the robber, ready to slice"),
      # macOS writes a narrow no-break space (U+202F) before AM/PM in a screenshot's name.
      Tile.new(source: "Projects/catan/models/Screenshot 2024-07-16 at 10.35.23\u202FAM.stl",
               alt: "An STL file: a robber figure as a print mesh")
    ].freeze

    def self.enabled? = Tinkerex::Demo.enabled?

    # Renders every tile, then writes them all, so a refusal leaves the wall as it was.
    def self.render_wall(seed_dir: SEED_DIR, out_dir: OUT_DIR, tiles: TILES, size: SIZE)
      rendered = tiles.map { |tile| [ tile, render_tile(tile, seed_dir: Pathname(seed_dir), size:) ] }
      out_dir = Pathname(out_dir)
      out_dir.mkpath
      rendered.map { |tile, bytes| out_dir.join(File.basename(tile.asset)).tap { |path| path.binwrite(bytes) } }
    end

    def self.render_tile(tile, seed_dir:, size:)
      path = seed_dir.join(tile.source)
      raise Error, "#{tile.source} is not in #{seed_dir}" unless path.file?

      renderer = Previews::Registry.for_filename(path.basename.to_s)
      raise Error, "no preview renderer claims #{tile.source}" if renderer.nil?
      unless Previews::Registry.available_for?(renderer, "thumbnail")
        raise Error, "#{renderer.name}'s toolchain is not on this machine, so #{tile.source} cannot render here"
      end

      # A renderer's failure is re-raised naming the tile, so `landing:wall` says which file broke.
      # StandardError, never Exception: NotImplementedError is a ScriptError and stays loud (§14a).
      result = begin
        Previews::Registry.render(renderer, path.binread, ext: tile.ext, kind: "thumbnail", size:)
      rescue StandardError => e
        raise Error, "#{tile.source} could not be rendered: #{e.class}: #{e.message}"
      end
      raise Error, "#{tile.source} rendered #{result[:content_type].inspect}, not a PNG" unless result[:content_type] == "image/png"
      raise Error, "#{tile.source} rendered no bytes" if result[:bytes].to_s.empty?

      result[:bytes]
    end
  end
end
