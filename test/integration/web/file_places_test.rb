require "test_helper"

module Web
  # THE LASER, CNC AND DESIGN PLACES (2026-12-08, Files::PlacesController): three Library galleries
  # under the sidebar's Places, each every file of its kind in the whole library, grouped by project.
  # BACKEND-NEUTRAL by construction: they read `nodes`, which all three adapters populate, and the
  # thumbnails through the port's catalog-only stat_all.
  class FilePlacesTest < ActionDispatch::IntegrationTest
    PASSWORD = "correct horse battery staple".freeze

    setup do
      @user = User.create!(email: "places-#{SecureRandom.hex(4)}@example.com",
                           password: PASSWORD, confirmed_at: Time.current)
      sign_in_web!(@user, password: PASSWORD)

      #   /tray.mage                      cnc, at the root
      #   /readme.md                      no place
      #   /Projects/lamp/                 (d-lamp)  claimed by the Lamp project
      #   /Projects/lamp/base.gcode       cnc
      #   /Projects/lamp/front.ai         design
      #   /Projects/lamp/laser/           (d-lamp-laser)
      #   /Projects/lamp/laser/shade.lbrn2
      #   /Projects/lamp/laser/LID.LBRN2  an upper-case extension still counts
      #   /loose/                         (d-loose) no project
      #   /loose/box.lbrn                 laser (LightBurn v1)
      #   /loose/logo.svg, part.dxf       design
      #   /loose/bracket.stl              a 3D model, in no place here
      #   /loose/._shade.lbrn2            a macOS AppleDouble stub: a dot-file, hidden
      #   /loose/gone.lbrn2               tombstoned
      #   /loose/alias.lbrn2              a symlink, which is not a LightBurn file
      @user.nodes.create!(node_id: "d-projects", name: "Projects", kind: "dir")
      @user.nodes.create!(node_id: "d-lamp", name: "lamp", kind: "dir", parent_node_id: "d-projects")
      @user.nodes.create!(node_id: "d-lamp-laser", name: "laser", kind: "dir", parent_node_id: "d-lamp")
      @user.nodes.create!(node_id: "d-loose", name: "loose", kind: "dir")
      @lamp = @user.maker_projects.create!(name: "Lamp")
      @lamp.update_column(:folder_node_id, "d-lamp")

      file("tray.mage", nil, mtime: 6)
      file("readme.md", nil, mtime: 6)
      file("base.gcode", "d-lamp", mtime: 5)
      file("front.ai", "d-lamp", mtime: 4)
      file("shade.lbrn2", "d-lamp-laser", mtime: 3)
      file("LID.LBRN2", "d-lamp-laser", mtime: 9)
      file("box.lbrn", "d-loose", mtime: 7)
      file("logo.svg", "d-loose", mtime: 2)
      file("part.dxf", "d-loose", mtime: 8)
      file("bracket.stl", "d-loose", mtime: 1)
      file("._shade.lbrn2", "d-loose", mtime: 1)
      file("gone.lbrn2", "d-loose", mtime: 1).update!(deleted: true)
      file("alias.lbrn2", "d-loose", mtime: 1).update!(kind: "symlink")
    end

    def file(name, parent, mtime:)
      @user.nodes.create!(node_id: "n-#{name}", name:, kind: "file", parent_node_id: parent,
                          mtime: mtime * 1_000_000_000, size: 5)
    end

    def card_names = css_select(".place-card .model-name").map { |n| n.text.strip }

    test "each place lists exactly its own kinds of file, from anywhere in the library" do
      { "laser" => %w[LID.LBRN2 box.lbrn shade.lbrn2],
        "cnc" => %w[base.gcode tray.mage],
        "design" => %w[front.ai logo.svg part.dxf] }.each do |place, names|
        get files_place_path(place)
        assert_response :success
        assert_equal names.sort, card_names.sort, "the #{place} place listed the wrong files"
      end
    end

    # The exclusions, each named: a mutation dropping `visible_entries`, `present` or `kind: "file"`
    # puts its file back on the page.
    test "a dot-file, a tombstone and a symlink are not laser files" do
      get files_place_path("laser")
      %w[._shade.lbrn2 gone.lbrn2 alias.lbrn2].each do |name|
        assert_not_includes card_names, name
      end
    end

    test "the files are grouped by the project whose folder holds them, the loose ones last" do
      get files_place_path("laser")
      heads = css_select(".models-group h2.group-head").map { |h| h.text.squish }
      assert_equal [ "Lamp (2)", "Not in a project (1)" ], heads
      assert_select ".models-group h2.group-head a[href=?]", project_path(@lamp), text: "Lamp"
      # A file two folders below the project's own is still the project's.
      assert_select ".models-group:first-child .model-name", text: "shade.lbrn2"
    end

    test "with no project claiming a folder there is one group and no heading" do
      @lamp.update_column(:folder_node_id, nil)
      get files_place_path("laser")
      assert_select ".models-group", count: 1
      assert_select ".models-group h2.group-head", count: 0
      # Nothing to fold: a lone unheaded group is no panel, and there is no bar to fold it with.
      assert_select "details.models-group", count: 0
      assert_select ".group-bar", count: 0
      assert_equal %w[LID.LBRN2 box.lbrn shade.lbrn2], card_names.sort
    end

    def heads = css_select(".models-group h2.group-head").map { |h| h.text.squish }

    # THE SORT ORDERS THE PROJECTS TOO (2026-12-08). A second project, Arbor, whose name sorts before
    # Lamp's and whose newest file (5) is older than Lamp's (9), so recent puts Lamp first and name
    # puts Arbor first. Its one file is named zebra so that the FILES sorted by name also reach Lamp
    # first: without that, files in name order would happen to meet the projects A to Z, and a page
    # that dropped the projects' own name sort would still read green. The loose box.lbrn (7) is
    # newer than Arbor's file, and "Not in a project" still comes last under both.
    test "recent leads with the project holding the newest file, name puts projects A to Z, loose last" do
      @user.nodes.create!(node_id: "d-arbor", name: "arbor", kind: "dir", parent_node_id: "d-projects")
      @user.maker_projects.create!(name: "Arbor").update_column(:folder_node_id, "d-arbor")
      file("zebra.lbrn2", "d-arbor", mtime: 5)

      get files_place_path("laser")
      assert_equal [ "Lamp (2)", "Arbor (1)", "Not in a project (1)" ], heads

      get files_place_path("laser", sort: "name")
      assert_equal [ "Arbor (1)", "Lamp (2)", "Not in a project (1)" ], heads
    end

    # EACH PROJECT IS A PANEL THAT FOLDS, and a fold is remembered per place in a cookie the server
    # reads, so a closed panel is drawn closed in the first byte rather than opened and then shut.
    test "every headed group is a details panel with the project's key and the bar that folds them all" do
      get files_place_path("laser")
      assert_select "[data-controller=groups][data-groups-cookie-value=groups_closed_laser]" do
        # Hidden until the controller connects: without JavaScript the buttons would do nothing.
        assert_select ".group-bar[hidden] button", count: 2
        assert_select ".models-groups details.models-group[open]", count: 2
        assert_select "details.models-group[data-group-key=?] > summary h2.group-head a", @lamp.id.to_s, text: "Lamp"
        assert_select "details.models-group[data-group-key=none] > summary h2.group-head", text: /Not in a project/
      end
    end

    test "a project folded on one place is drawn closed there and nowhere else" do
      cookies["groups_closed_laser"] = @lamp.id.to_s
      cookies["groups_closed_cnc"] = "none"

      get files_place_path("laser")
      assert_select "details.models-group[data-group-key=?]:not([open])", @lamp.id.to_s
      assert_select "details.models-group[data-group-key=none][open]"

      get files_place_path("cnc")
      assert_select "details.models-group[data-group-key=?][open]", @lamp.id.to_s
      assert_select "details.models-group[data-group-key=none]:not([open])"
    end

    # The server trusts nothing in the cookie beyond a project id or `none`, the shell cookies' rule.
    test "a cookie holding anything but project ids and none folds nothing" do
      cookies["groups_closed_laser"] = "abc.#{@lamp.id}x.-1.<b>"
      get files_place_path("laser")
      assert_response :success
      assert_select "details.models-group", count: 2
      assert_select "details.models-group:not([open])", count: 0
    end

    test "a card opens its file through fileopen and names the folder it sits in" do
      get files_place_path("cnc")
      assert_select "a.place-card[href=?][data-action~='click->fileopen#click']", file_path("n-base.gcode") do
        assert_select ".model-facts-folder", text: "Projects/lamp"
      end
      # A file at the library root is in the Library, not in a folder named "".
      assert_select "a.place-card[href=?] .model-facts-folder", file_path("n-tray.mage"), text: "Library"
    end

    # EVERY CARD IS A POLL CELL UNDER ONE thumbs CONTROLLER. A file with no preview row yet spins
    # (these have no content token, so no row is ever made for them here), and the poll resolves it.
    test "every card's cover is a thumbnail cell the one poll can resolve" do
      get files_place_path("laser")
      assert_select ".place-groups[data-controller='thumbs']", count: 1
      assert_select "a.place-card[href=?] .thumb.file-cell[data-node-id='n-shade.lbrn2'][data-ext='LBRN']",
                    file_path("n-shade.lbrn2") do
        assert_select ".thumb-spinner"
      end
      assert_select ".place-card .thumb.file-cell", count: 3
    end

    # A FILE NO RENDERER CLAIMS DRAWS ITS TERMINAL BADGE, NEVER A SPINNER the poll would not ask
    # about. Unreachable with today's vocabulary (g-code renders as text), so the registry is told to
    # forget .gcode for the request: the card hands the thumb partial the name, which is what decides.
    test "a file nothing renders draws its type, not a spinner" do
      real = Maker::Previews::Registry.method(:for_filename)
      replacing(Maker::Previews::Registry, :for_filename, ->(name) { name.to_s.end_with?(".gcode") ? nil : real.call(name) }) do
        get files_place_path("cnc")
      end
      assert_select "a.place-card[href=?] .thumb-spinner", file_path("n-base.gcode"), count: 0
      assert_select "a.place-card[href=?] .thumb-icon", file_path("n-base.gcode"), text: "GCOD"
    end

    test "recent puts the newest first and name sorts without regard to case" do
      get files_place_path("laser")
      assert_equal %w[LID.LBRN2 shade.lbrn2], css_select(".models-group:first-child .model-name").map { |n| n.text.strip }

      @lamp.update_column(:folder_node_id, nil)
      get files_place_path("laser", sort: "name")
      assert_equal %w[box.lbrn LID.LBRN2 shade.lbrn2], card_names
      assert_select "select[name=sort] option[selected][value=name]"
    end

    test "the search narrows the place and keeps to it" do
      get files_place_path("design", q: "LOGO")
      assert_equal %w[logo.svg], card_names
      assert_select ".toolbar-count", text: "1 design file"
    end

    test "a type chip narrows to one extension, and only the held ones get a chip" do
      get files_place_path("cnc")
      chips = css_select(".place-exts a.chip").map { |a| a.text.strip }
      # .gco, .nc, .tap and .ngc are CNC files this library has none of.
      assert_equal %w[All .gcode .mage], chips
      assert_select ".place-exts a.chip.active[aria-current='true']", text: "All"

      get files_place_path("cnc", ext: "mage")
      assert_equal %w[tray.mage], card_names
      assert_select ".place-exts a.chip.active[aria-current='true']", text: ".mage"
      # The search box keeps the type, so pressing Enter in it does not drop the chip.
      assert_select "form.place-toolbar input[type=hidden][name=ext][value=mage]"
    end

    test "an extension that is not the place's is ignored, never a way into another place" do
      get files_place_path("cnc", ext: "lbrn2")
      assert_equal %w[base.gcode tray.mage], card_names.sort
      assert_select "form.place-toolbar input[name=ext]", count: 0
    end

    test "a place with only one of its types draws no chips" do
      get files_place_path("laser", q: "shade")
      assert_equal %w[shade.lbrn2], card_names
      # Both LightBurn extensions are held, so the row stays: the chips are what the place holds.
      assert_select ".place-exts a.chip", count: 3

      @user.nodes.where(node_id: "n-box.lbrn").update_all(deleted: true)
      get files_place_path("laser")
      assert_select ".place-exts", count: 0
    end

    test "a filter that matches nothing offers the way back" do
      get files_place_path("design", q: "no such drawing")
      assert_select "p.empty", text: /No design files match/
      assert_select "p.empty a[href=?]", files_place_path("design"), text: "Clear filters"
    end

    test "an empty place says what lands there" do
      @user.nodes.where(kind: "file").update_all(deleted: true)
      get files_place_path("cnc")
      assert_select "p.empty", text: /No CNC files yet\. G-code and MillMage projects \(\.gcode, \.gco, \.nc, \.tap, \.ngc or \.mage\)/
      assert_select ".models-groups", count: 0
    end

    test "a cut is announced rather than passed off as everything" do
      with_const(Files::PlacesController, :LIMIT, 2) do
        get files_place_path("laser")
      end
      assert_equal 2, card_names.size
      assert_select ".place-truncated", text: /Showing the first 2 of\s+3\./
      assert_select ".toolbar-count", text: "3 laser files"
    end

    test "the place lights its own link and only it, under a Library breadcrumb" do
      { "laser" => "Laser", "cnc" => "CNC", "design" => "Design" }.each do |key, label|
        get files_place_path(key)
        assert_select "aside.rail a.rail-link[aria-current='page']", count: 1, text: label
        assert_select "header.topbar nav.breadcrumb a[href=?]", files_path, text: "Library"
        assert_select "header.topbar nav.breadcrumb [aria-current='page']", text: label
        # The phone tab bar has no place of its own for it, so the Library tab lights.
        assert_select "nav.tabbar a.tabbar-link[aria-current='page']", count: 1, text: "Library"
      end
    end

    test "the sidebar lists the three places after 3D models, each with its own glyph" do
      get files_path
      labels = css_select("aside.rail .rail-nav[aria-label='Main'] ul")[2].css("a.rail-link").map { |a| a.text.strip }
      assert_equal [ "3D models", "Laser", "CNC", "Design" ], labels.first(4)
      %w[laser cnc design].each do |key|
        assert_select "aside.rail a.rail-place[href=?] svg.rail-icon path[d=?]", files_place_path(key),
                      ShellHelper::ICON_PATHS.fetch(key.to_sym)
      end
    end

    test "a crafted filter is ignored rather than a 500" do
      get files_place_path("laser"), params: { q: { a: "b" }, ext: [ "lbrn" ], sort: { x: "y" } }
      assert_response :success
      assert_equal %w[LID.LBRN2 box.lbrn shade.lbrn2], card_names.sort
    end

    # The route's constraint takes the three words and no other: a near miss still reaches files#show,
    # which answers a missing file by going back to the Library.
    test "any other word under /files is still a file id, not a place" do
      get "/files/lasers"
      assert_redirected_to files_path
      assert_equal "laser", Rails.application.routes.recognize_path("/files/laser")[:place]
      assert_equal "files/models", Rails.application.routes.recognize_path("/files/models")[:controller]
    end

    private

    # The house stub helper (test/support/mcp_client.rb carries the same body; Minitest 6 has no
    # Object#stub). Replaces a SINGLETON method for the block, removing an inherited one after.
    def replacing(owner, name, replacement)
      mod = owner.singleton_class
      own = mod.instance_methods(false).include?(name)
      original = mod.instance_method(name)
      mod.define_method(name, &replacement)
      yield
    ensure
      own ? mod.define_method(name, original) : mod.remove_method(name)
    end

    # FilesTypeFilterTest's helper: shrink the bound rather than seed 2001 files. Safe because the
    # suite parallelises by process, never by thread.
    def with_const(owner, name, value)
      original = owner.const_get(name)
      owner.send(:remove_const, name)
      owner.const_set(name, value)
      yield
    ensure
      owner.send(:remove_const, name)
      owner.const_set(name, original)
    end
  end
end
