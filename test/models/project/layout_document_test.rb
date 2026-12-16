require "test_helper"

# THE ONE GRAMMAR (2026-09-09, the page editor; spec §4). Pure arithmetic over a Layout and a
# folder-name map — no rows, no port — so every rule here runs identically on the three legs.
class LayoutDocumentTest < ActiveSupport::TestCase
  MODELS = "d-models".freeze
  FIRMWARE = "d-firmware".freeze
  FOLDERS = [ [ FIRMWARE, true ], [ MODELS, false ] ].freeze
  NAMES = { FIRMWARE => "firmware", MODELS => "models" }.freeze

  def key(id) = Project::PanelLayout.folder_key(id)

  def layout(overrides = nil)
    Project::PanelLayout.layout_for(overrides:, folders: FOLDERS)
  end

  def doc(overrides = nil) = Project::LayoutDocument.new(layout(overrides), NAMES)

  def entry(result, key) = result.draft["panels"].find { |e| e["key"] == key }

  # --- the draft -----------------------------------------------------------------------------

  # A STORED `views` MAP IS IN THE OVERRIDES ON PURPOSE: a row saved while panels had views still
  # holds one, and no entry of the draft may carry it.
  test "the draft lists every panel in order with hidden and width, and no entry carries a view" do
    d = doc({ "hidden" => %w[tasks], "views" => { key(MODELS) => "list" },
              "widths" => { "sheets" => "full" }, "titles" => { key(MODELS) => "Prints" } }).draft

    assert_equal 1, d["layout"]
    assert_equal layout.order, d["panels"].map { |e| e["key"] }
    files = d["panels"].find { |e| e["key"] == "attachments" }
    assert_equal({ "key" => "attachments", "hidden" => false, "width" => "half" }, files)
    models = d["panels"].find { |e| e["key"] == key(MODELS) }
    assert d["panels"].none? { |e| e.key?("view") }, "no entry carries a view"
    assert_equal "Prints", models["title"]
    refute models.key?("intro"), "an unset intro is absent, not nil"
    tasks = d["panels"].find { |e| e["key"] == "tasks" }
    assert tasks["hidden"]
    assert_equal "full", d["panels"].find { |e| e["key"] == "sheets" }["width"], "the stored width, the opposite of the default"
  end

  # --- export ----------------------------------------------------------------------------------

  test "to_yaml names folders by name, writes width always, title/intro/hidden when set, and never a view" do
    text = doc({ "hidden" => %w[wiring], "views" => { key(MODELS) => "list" },
                 "titles" => { key(MODELS) => "Prints" },
                 "intros" => { key(MODELS) => "Everything you need to print: sliced." } }).to_yaml(project_name: "Desk Lamp")

    assert text.start_with?("# Desk Lamp, page layout."), text.lines.first
    assert_includes text, "layout: 1\n"
    assert_includes text, "- panel: attachments\n  width: half\n"
    refute_includes text, "view:"
    # The QUOTE STYLE is Psych's to choose (single today; a version bump could pick double), so
    # the structural pin is the entry shape and the durable guard is the round trip below.
    assert_match(/- folder: models\n  title: Prints\n  intro: .Everything you need to print: sliced\..\n  width: half\n/, text)
    assert_includes text, "- panel: wiring\n  width: half\n  hidden: true\n"
    assert_includes text, "- panel: tasks\n  width: half\n"
    refute_includes text, "d-models", "a node id never appears in the shareable form"
    refute_includes text, "hidden: false"
  end

  # TOTAL LIKE THE LAYOUT (found in review): the names map and the layout are built from one
  # listing in production, but the export must not be the one path that raises when they differ.
  test "to_yaml leaves out a folder it has no name for rather than raising" do
    d = Project::LayoutDocument.new(layout, { FIRMWARE => "firmware" })

    text = d.to_yaml(project_name: "Lamp")

    assert_includes text, "- folder: firmware\n"
    # THE FOLDER ENTRY, NOT THE WORD: since 2026-10-21 `models` is also a fixed PANEL key
    # (`- panel: models`), so a bare "models" substring no longer says anything about this folder.
    refute_includes text, "folder: models"
    refute_includes text, MODELS
    assert d.parse(text).ok?, "what it exports it can read back"
  end

  test "export then parse is the identity on a layout with every attribute set" do
    d = doc({ "order" => [ "attachments", key(MODELS), "calculations", "tasks", "build_log", key(FIRMWARE) ] + %w[bom wiring releases sheets publish],
              "hidden" => %w[wiring sheets], "views" => { key(MODELS) => "list", "attachments" => "list" },
              "widths" => { "tasks" => "full", "calculations" => "half" },
              "titles" => { key(MODELS) => "Prints", "tasks" => "To do" },
              "intros" => { key(MODELS) => "Sliced for 0.2 mm." } })

    result = d.parse(d.to_yaml(project_name: "Lamp"))

    assert result.ok?, result.errors.inspect
    assert_equal [], result.notes
    assert_equal d.draft, result.draft
  end

  # --- parse: the grammar -----------------------------------------------------------------------

  test "parse merges into the base draft when one is given, so an unsaved change survives Apply" do
    d = doc
    base = d.from_draft("layout" => 1, "panels" => [ { "key" => "tasks", "hidden" => true, "width" => "full" } ]).draft

    result = d.parse("layout: 1\npanels:\n  - panel: bom\n    hidden: true\n", base: base)

    assert result.ok?, result.errors.inspect
    assert entry(result, "tasks")["hidden"], "the base's unsaved hide survives"
    assert_equal "full", entry(result, "tasks")["width"]
    assert entry(result, "bom")["hidden"]
    assert_equal "bom", result.draft["panels"].first["key"]
  end

  test "parse: a folder is looked up by name and becomes its key" do
    result = doc.parse("layout: 1\npanels:\n  - folder: models\n    title: Prints\n")

    assert result.ok?, result.errors.inspect
    assert_equal key(MODELS), result.draft["panels"].first["key"]
    assert_equal "Prints", entry(result, key(MODELS))["title"]
  end

  test "parse: listed entries take the order given, unlisted panels follow in their current relative order" do
    result = doc.parse("layout: 1\npanels:\n  - panel: tasks\n  - panel: bom\n")

    assert result.ok?
    order = result.draft["panels"].map { |e| e["key"] }
    assert_equal %w[tasks bom], order.first(2)
    rest = layout.order - %w[tasks bom]
    assert_equal rest, order[2..], "the unmentioned keep their relative order"
  end

  test "parse: an attribute not given keeps the draft's current value; a given one replaces it" do
    result = doc({ "titles" => { "tasks" => "To do" }, "widths" => { "tasks" => "full" } })
               .parse("layout: 1\npanels:\n  - panel: tasks\n    width: half\n")

    assert result.ok?
    assert_equal "To do", entry(result, "tasks")["title"]
    assert_equal "half", entry(result, "tasks")["width"]
  end

  test "parse: a folder this project lacks is skipped with a note, and the rest applies" do
    result = doc.parse("layout: 1\npanels:\n  - folder: enclosure\n    width: half\n  - panel: tasks\n    width: full\n")

    assert result.ok?
    assert_equal [ "This project has no folder named “enclosure”; that entry was skipped." ], result.notes
    assert_equal "full", entry(result, "tasks")["width"]
    assert_equal layout.order.size, result.draft["panels"].size
  end

  test "parse: hidden on an always-shown panel is ignored with a note" do
    result = doc.parse("layout: 1\npanels:\n  - panel: attachments\n    hidden: true\n")

    assert result.ok?
    refute entry(result, "attachments")["hidden"]
    assert_equal [ "Files is always shown; `hidden` was ignored." ], result.notes
  end

  # PUBLISH LEFT THE PAGE (2026-10-26, the edit area; spec 2026-10-26-project-edit-area §4). Every
  # YAML the editor exported before then lists it, and an unknown panel blocks Apply, so it is a
  # RETIRED key: skipped with one note on both paths, never an error. A misspelling still is one
  # (the error test below keeps `tsaks`), which is what keeps this a list rather than a loosening.
  test "parse: a layout exported before Publish left the page applies, skipping it with one note" do
    result = doc.parse("layout: 1\npanels:\n  - panel: publish\n  - panel: tasks\n  - panel: publish\n    width: full\n")

    assert result.ok?, result.errors.inspect
    refute_includes result.draft["panels"].map { |e| e["key"] }, "publish"
    assert_equal "tasks", result.draft["panels"].first["key"]
    assert_equal [ "Publishing has its own tab now; that entry was skipped." ], result.notes
  end

  test "from_draft: a draft naming publish (a page opened before the change) saves without it" do
    result = doc.from_draft("layout" => 1, "panels" => [ { "key" => "tasks" }, { "key" => "publish", "hidden" => false, "width" => "half" } ])

    assert result.ok?, result.errors.inspect
    refute_includes result.draft["panels"].map { |e| e["key"] }, "publish"
    assert_equal [ "Publishing has its own tab now; that entry was skipped." ], result.notes
  end

  test "parse: each error names its entry and blocks Apply" do
    cases = {
      "layout: 1\npanels:\n  - panel: tsaks\n"                          => /Entry 1: unknown panel “tsaks”/,
      "layout: 1\npanels:\n  - panel: tasks\n    hiden: true\n"         => /Entry 1: unknown attribute “hiden”/,
      # BOTH DISCRIMINATOR MESSAGES NAME ALL THREE: one condition, one answer — a message per pair
      # would be the shape §14a forbids, and "neither `panel` nor `folder`" would send a reader
      # looking for the third.
      "layout: 1\npanels:\n  - panel: tasks\n    folder: models\n"      => /Entry 1 names more than one of `panel`, `folder` and `tab`/,
      "layout: 1\npanels:\n  - panel: tasks\n    width: wide\n"         => /Entry 1: width must be full or half/,
      "layout: 1\npanels:\n  - panel: tasks\n    title: #{'x' * 61}\n"  => /Entry 1: the title is over 60 characters/,
      "layout: 1\npanels:\n  - panel: tasks\n    intro: #{'x' * 201}\n" => /Entry 1: the intro is over 200 characters/,
      "layout: 1\npanels:\n  - panel: tasks\n    hidden: yes please\n"  => /Entry 1: hidden must be true or false/,
      "layout: 1\npanels:\n  - tasks\n"                                 => /Entry 1 is not a mapping/,
      "layout: 1\npanels:\n  - width: full\n"                           => /Entry 1 names none of `panel`, `folder` or `tab`/,
      "layout: 1\npanels:\n  - panel: tasks\n  - panel: tasks\n"        => /Entry 2 names To-dos a second time/,
      "layout: 2\npanels: []\n"                                         => /newer than this server/,
      "layout: 2.0\npanels: []\n"                                       => /newer than this server/,
      "panels: []\n"                                                    => /`layout: 1` is required/,
      "layout: 1\npanels: {}\n"                                         => /`panels` must be a list/,
      "layout: 1\npanels: []\nlook: dark\n"                             => /Unknown key “look” at the top level/,
      "- just\n- a list\n"                                              => /must be a mapping/,
      "layout: 1\npanels:\n  - panel: tasks\n   width: [\n"             => /Line \d+, column \d+/,
      "x" * (16 * 1024 + 1)                                             => /over 16 KB/,
      # 8,193 CHARACTERS but 16,386 BYTES: the cap is bytes, and a `length` would let this through
      # while the ASCII case above stayed green (found in review).
      "é" * (8 * 1024 + 1)                                              => /over 16 KB/
    }
    cases.each do |text, message|
      result = doc.parse(text)
      refute result.ok?, "expected an error for #{text.inspect[0, 60]}"
      assert_match message, result.errors.join(" "), text.inspect[0, 60]
    end
  end

  test "parse: safe_load refuses tags and aliases rather than instantiating anything" do
    refute doc.parse("layout: 1\npanels: !ruby/object:Object {}\n").ok?
    refute doc.parse("a: &x 1\nlayout: 1\npanels: *x\n").ok?
  end

  # --- from_draft: the browser's document ------------------------------------------------------

  test "from_draft validates like parse and drops a folder key that is no longer in the vocabulary, with a note" do
    result = doc.from_draft("layout" => 1, "panels" => [
      { "key" => "tasks", "hidden" => true, "width" => "full" },
      { "key" => key("d-vanished"), "hidden" => false, "width" => "full" },
      # A `view` from a draft is accepted and ignored, never refused (RETIRED_ATTRIBUTES).
      { "key" => "attachments", "hidden" => true, "width" => "full", "view" => "list", "title" => "Stuff" }
    ])

    assert result.ok?, result.errors.inspect
    assert_equal %w[tasks attachments], result.draft["panels"].map { |e| e["key"] }.first(2)
    assert entry(result, "tasks")["hidden"]
    refute entry(result, "attachments")["hidden"]
    refute entry(result, "attachments").key?("view"), "the draft's view is ignored"
    assert_equal "Stuff", entry(result, "attachments")["title"], "and the rest of its entry applies"
    refute_includes result.notes, Project::LayoutDocument::RETIRED_ATTRIBUTES.fetch("view"), "a draft's view says nothing"
    assert_includes result.notes, "A folder changed on disk while you were editing; its panel keeps its defaults."
    assert_includes result.notes, "Files is always shown; `hidden` was ignored."
  end

  test "from_draft refuses a fixed key it does not know and anything that is not a draft" do
    refute doc.from_draft("layout" => 1, "panels" => [ { "key" => "../../etc" } ]).ok?
    refute doc.from_draft("nope").ok?
    refute doc.from_draft("layout" => 1, "panels" => "x").ok?
  end

  # --- the column ----------------------------------------------------------------------------

  test "column writes the five maps the layout reads back, and only the set values" do
    result = doc.parse(<<~YAML)
      layout: 1
      panels:
        - folder: models
          title: Prints
          intro: Sliced.
          view: list
        - panel: tasks
          hidden: true
    YAML
    column = doc.column(result.draft)

    assert_equal layout.order.size, column["order"].size
    assert_equal [ key(MODELS), "tasks" ], column["order"].first(2)
    assert_equal %w[tasks], column["hidden"]
    assert_equal %w[hidden intros order titles widths], column.keys.sort, "no `views` map, a pasted view included"
    assert_equal({ key(MODELS) => "Prints" }, column["titles"])
    assert_equal({ key(MODELS) => "Sliced." }, column["intros"])
    assert_equal "half", column["widths"][key(MODELS)]
    assert_equal "half", column["widths"]["tasks"]

    round = Project::PanelLayout.layout_for(overrides: column, folders: FOLDERS)
    assert_equal result.draft, Project::LayoutDocument.new(round, NAMES).draft, "the column reads back as the same draft"
  end

  # --- a retired attribute: view ------------------------------------------------------------------
  #
  # Layout text this app once exported carries `view:` on panel and folder entries. Text naming one
  # still applies: the setting is skipped with one note however many entries carry it, and every
  # other attribute on those entries applies. RETIRED_PAGE_KEYS' rule, for an entry attribute.
  test "layout text with view on its entries applies, skipping each view with one note" do
    result = doc.parse(<<~YAML)
      layout: 1
      panels:
        - panel: attachments
          view: list
        - folder: models
          view: browser
          width: full
        - folder: firmware
          view: tiles
    YAML

    assert result.ok?, result.errors.inspect
    assert_equal [ "Panels have no views now; that setting was skipped." ], result.notes
    assert_equal "full", entry(result, key(MODELS))["width"], "the entry's other attributes apply"
    assert result.draft["panels"].none? { |e| e.key?("view") }, "no view reaches the draft"
    refute doc.column(result.draft).key?("views"), "and none reaches Save"
  end

  # --- the page (2026-09-09; spec §5) ----------------------------------------------------------

  IMG_SIDE = "n-side".freeze
  IMG_FRONT = "n-front".freeze
  IMAGES = { IMG_SIDE => "photos/side.jpg", IMG_FRONT => "photos/lamp-front.jpg" }.freeze

  def pdoc(overrides = nil, page: { "cover" => IMG_FRONT })
    Project::LayoutDocument.new(layout(overrides), NAMES, images: IMAGES, page:)
  end

  test "the draft carries the page, and no panel entry carries a kind" do
    d = pdoc.draft
    assert_equal({ "cover" => IMG_FRONT }, d["page"])
    assert d["panels"].none? { |e| e.key?("kind") }, d["panels"].inspect
  end

  test "to_yaml writes the cover by path, and a cover outside the folder becomes a comment" do
    text = pdoc.to_yaml(project_name: "Lamp")
    assert_includes text, "page:\n  cover: photos/lamp-front.jpg\n"
    refute_includes text, "description:", "the README is the description; the layout text never carries one"
    refute_includes text, IMG_FRONT

    outside = pdoc(page: { "cover" => "n-elsewhere" }).to_yaml(project_name: "Lamp")
    assert_includes outside, "# cover: set from a file outside the project folder; the picker cannot name it\n"
    # THE COMMENT ITSELF SPELLS `cover:`, so the pin is that no `page` MAPPING was written — the
    # plan's `refute_includes outside, "cover:"` can never pass beside the line above it.
    refute_includes outside, "page:"
  end

  test "export then parse is the identity with the page" do
    d = pdoc({ "hidden" => %w[tasks], "widths" => { "readme" => "half" } })
    result = d.parse(d.to_yaml(project_name: "Lamp"))
    assert result.ok?, result.errors.inspect
    assert_equal [], result.notes
    assert_equal d.draft, result.draft
  end

  test "parse: the page section replaces what is given, keeps what is absent, and notes a cover it cannot find" do
    result = pdoc.parse("layout: 1\npage:\n  cover: photos/side.jpg\npanels: []\n")
    assert result.ok?
    assert_equal({ "cover" => IMG_SIDE }, result.draft["page"])

    result = pdoc.parse("layout: 1\npage: {}\npanels: []\n")
    assert result.ok?
    assert_equal({ "cover" => IMG_FRONT }, result.draft["page"], "an absent cover keeps the current one")

    result = pdoc.parse("layout: 1\npage:\n  cover: photos/nope.jpg\npanels: []\n")
    assert result.ok?
    assert_equal IMG_FRONT, result.draft["page"]["cover"]
    assert_equal [ "No image at “photos/nope.jpg” in the project folder; the cover was left as it is." ], result.notes

    result = pdoc.parse("layout: 1\npage:\n  cover: ~\npanels: []\n")
    assert result.ok?
    assert_nil result.draft["page"]["cover"], "an explicit null clears the cover"
  end

  test "from_draft refuses a page that is not a mapping" do
    refute pdoc.from_draft("layout" => 1, "page" => "nope", "panels" => []).ok?
  end

  test "page_from hands Save the cover" do
    result = pdoc.parse("layout: 1\npage:\n  cover: photos/side.jpg\npanels: []\n")
    assert_equal({ "cover_node_id" => IMG_SIDE }, pdoc.page_from(result.draft))
    assert_nil pdoc.page_from("layout" => 1, "panels" => []), "no page section, nothing to write"
  end

  # THE README IS THE DESCRIPTION (2026-12-11, the pared project page), and layout text this app
  # once exported still names `page.description`. That text must still apply: the key is skipped
  # with one note, the way a retired panel is, and never reaches what Save writes. A misspelling
  # under `page` is still an error (the "Unknown key" case above).
  test "a retired page key applies with one note and never reaches Save" do
    result = pdoc.parse("layout: 1\npage:\n  description: Rewritten.\n  cover: photos/side.jpg\npanels: []\n")
    assert result.ok?, result.errors.inspect
    assert_equal [ Project::LayoutDocument::RETIRED_PAGE_KEYS.fetch("description") ], result.notes
    assert_equal "The description is the README now; that key was skipped.", result.notes.first
    assert_equal({ "cover" => IMG_SIDE }, result.draft["page"], "the rest of the page still applies")
    assert_equal({ "cover_node_id" => IMG_SIDE }, pdoc.page_from(result.draft))

    from_browser = pdoc.from_draft("layout" => 1, "page" => { "description" => "x", "cover" => nil }, "panels" => [])
    assert from_browser.ok?, "an editor tab opened before the change still saves"
    assert_equal({ "cover_node_id" => nil }, pdoc.page_from(from_browser.draft))
  end

  # --- retired content blocks (2026-12-11, the pared project page) -------------------------------
  #
  # Content blocks left the page, and layout text this app once exported carries `- block:`
  # entries, with an `id:` and the kind's own fields. That text must still apply: each block entry
  # is skipped, the note is said once however many there are, and nothing about the entry is read,
  # so a field that is no panel's attribute is not an error either. RETIRED_PANELS' rule.
  test "layout text naming a block between two panels applies, notes it once, and keeps both panels in order" do
    text = <<~YAML
      layout: 1
      panels:
        - panel: tasks
        - block: text
          id: aaaaaaaaaaaa
          heading: Why a printed shade
          body: A paper shade yellows.
          width: full
        - panel: build_log
        - block: link
          url: https://a.example
          title: A
    YAML
    result = doc.parse(text)

    assert result.ok?, result.errors.inspect
    assert_equal [ "Content blocks were removed; that entry was skipped." ], result.notes
    keys = result.draft["panels"].map { |e| e["key"] }
    assert_equal %w[tasks build_log], keys.first(2)
    assert keys.none? { |k| k.start_with?("block:") }, keys.inspect
    assert_equal doc.draft["panels"].size, keys.size, "nothing added, nothing lost"
  end

  test "a draft from an editor opened before blocks left saves without them, with the note" do
    result = doc.from_draft("layout" => 1, "panels" => [
      { "key" => "block:aaaaaaaaaaaa", "kind" => "text", "body" => "x", "hidden" => false, "width" => "full" },
      { "key" => "tasks", "hidden" => false, "width" => "half" } ])

    assert result.ok?, result.errors.inspect
    assert_equal [ "Content blocks were removed; that entry was skipped." ], result.notes
    assert_equal "tasks", result.draft["panels"].first["key"]
    refute_includes result.draft["panels"].map { |e| e["key"] }, "block:aaaaaaaaaaaa"
  end

  # --- retired panels: Photos, 3D models, Schematics ---------------------------------------------
  #
  # The three panels left the page, and layout text this app once exported names them. Text naming
  # one still applies: each entry is skipped with its panel's note, said once however many entries
  # name it, and the panels around it keep their order. RETIRED_PANELS' rule, as for `publish`.
  test "layout text naming photos between two panels applies, notes it once, and keeps both panels in order" do
    text = <<~YAML
      layout: 1
      panels:
        - panel: tasks
        - panel: photos
          width: full
        - panel: build_log
        - panel: photos
        - panel: schematics
    YAML
    result = doc.parse(text)

    assert result.ok?, result.errors.inspect
    assert_equal [ "The Photos panel was removed; that entry was skipped.",
                   "The Schematics panel was removed; that entry was skipped." ], result.notes
    keys = result.draft["panels"].map { |e| e["key"] }
    assert_equal %w[tasks build_log], keys.first(2)
    assert_empty keys & %w[photos schematics]
    assert_equal doc.draft["panels"].size, keys.size, "nothing added, nothing lost"
  end

  test "a draft from an editor opened before the 3D models panel left saves without it, with the note" do
    result = doc.from_draft("layout" => 1, "panels" => [
      { "key" => "models", "hidden" => false, "width" => "half" },
      { "key" => "tasks", "hidden" => false, "width" => "half" } ])

    assert result.ok?, result.errors.inspect
    assert_equal [ "The 3D models panel was removed; that entry was skipped." ], result.notes
    assert_equal "tasks", result.draft["panels"].first["key"]
    refute_includes result.draft["panels"].map { |e| e["key"] }, "models"
  end

  # --- tabs (2026-09-09; spec §4) --------------------------------------------------------------

  TAB_A = "3f9a1b2c4d5e".freeze
  TAB_B = "a0c4d8e2f611".freeze
  def tk(hex) = Project::PanelLayout.tab_key(hex)

  def tabbed
    doc({ "order" => [ "attachments", "sheets", tk(TAB_A), "build_log", "tasks", tk(TAB_B), key(MODELS), "publish" ],
          "titles" => { tk(TAB_A) => "Build", tk(TAB_B) => "Downloads" } })
  end

  test "the draft carries a tab as key, kind and name and nothing else, and the export writes tab and id in place" do
    d = tabbed.draft
    # The bare draft, not a Result: #entry reads `result.draft`, and finding the entry here reads
    # plainer than wrapping the hash in a one-field Struct to reuse that helper.
    assert_equal({ "key" => tk(TAB_A), "kind" => "tab", "name" => "Build" },
                 d["panels"].find { |e| e["key"] == tk(TAB_A) })

    text = tabbed.to_yaml(project_name: "Lamp")
    assert_includes text, "- panel: sheets\n  width: half\n- tab: Build\n  id: #{TAB_A}\n- panel: build_log\n"
    assert_includes text, "- tab: Downloads\n  id: #{TAB_B}\n- folder: models\n"
    # A TAB ENTRY IS `tab` AND `id` AND NOTHING ELSE, `id:` skipped so the check reaches the line
    # after it — the plan's `- tab: .*\n  (width|hidden):` could only ever see an attribute
    # written BEFORE the id, which is not where one would appear.
    refute_match(/- tab: [^\n]*\n(?:  id: [^\n]*\n)?  (?:width|hidden|view|title|intro):/, text)
  end

  test "Apply renames by id, matches by name ignoring case, and creates otherwise" do
    r = tabbed.parse("layout: 1\npanels:\n  - tab: Building\n    id: #{TAB_A}\n  - panel: build_log\n  - tab: DOWNLOADS\n  - tab: Photos\n  - panel: sheets\n")
    assert r.ok?, r.errors.inspect
    keys = r.draft["panels"].map { |e| e["key"] }
    assert_equal "Building", entry(r, tk(TAB_A))["name"], "a known id renames"
    assert_equal "DOWNLOADS", entry(r, tk(TAB_B))["name"], "the same name in another case is the same tab, renamed as written"
    created = r.draft["panels"].find { |e| e["kind"] == "tab" && e["key"].start_with?("tab:new-") }
    assert_equal "Photos", created["name"]
    assert_equal [ tk(TAB_A), "build_log", tk(TAB_B), created["key"], "sheets" ], keys.first(5)
    refute_includes keys, "publish"
  end

  test "a tab entry takes tab and id and nothing else, needs a name, and is capped at 30 characters" do
    r = tabbed.parse("layout: 1\npanels:\n  - tab: Build\n    id: #{TAB_A}\n    hidden: true\n")
    assert_equal [ "Entry 1: a tab takes only a name (“hidden” is not allowed)." ], r.errors

    r = tabbed.parse("layout: 1\npanels:\n  - tab: '   '\n")
    assert_equal [ "Entry 1: a tab needs a name." ], r.errors

    r = tabbed.parse("layout: 1\npanels:\n  - tab: #{'x' * 31}\n")
    assert_equal [ "Entry 1: the tab name is over 30 characters." ], r.errors
  end

  test "two tabs with one name, or more than eight, are errors on the merged result" do
    r = tabbed.parse("layout: 1\npanels:\n  - tab: build\n")
    assert r.ok?, "matching by name is not a duplicate: #{r.errors.inspect}"

    r = tabbed.parse("layout: 1\npanels:\n  - tab: Extra\n  - tab: extra\n")
    assert_equal [ "Two tabs are named “Extra”; tab names must differ." ], r.errors, "the name as written, not the downcased key"

    seven = (1..7).map { |i| "  - tab: T#{i}\n" }.join
    r = tabbed.parse("layout: 1\npanels:\n#{seven}")
    assert_equal [ "This page can hold 8 tabs; this would leave 9." ], r.errors
  end

  test "from_draft accepts a new-keyed tab, refuses a width or hidden on it, and refuses a tab key the layout does not know" do
    r = tabbed.from_draft({ "layout" => 1, "panels" => [
      { "key" => "attachments", "hidden" => false, "width" => "full" },
      { "key" => "tab:new-1", "kind" => "tab", "name" => "Notes" },
      { "key" => "tasks", "hidden" => false, "width" => "half" } ] })
    assert r.ok?, r.errors.inspect
    assert_equal "Notes", entry(r, "tab:new-1")["name"]

    r = tabbed.from_draft({ "layout" => 1, "panels" => [ { "key" => tk(TAB_A), "kind" => "tab", "name" => "Build", "width" => "half" } ] })
    assert_equal [ "Entry 1: a tab takes only a name (“width” is not allowed)." ], r.errors

    r = tabbed.from_draft({ "layout" => 1, "panels" => [ { "key" => tk("ffffffffffff"), "kind" => "tab", "name" => "Ghost" } ] })
    assert_equal [ "Entry 1: unknown tab “tab:ffffffffffff”." ], r.errors
  end

  test "the column puts a tab in order and titles and nowhere else, and an unmentioned tab keeps its place" do
    r = tabbed.parse("layout: 1\npanels:\n  - panel: tasks\n")
    col = tabbed.column(r.draft)
    # NARROWED FROM THE PLAN, which spelled the whole order out as eight keys: this layout also
    # carries the firmware folder and every other fixed panel, so the true claim is that the one
    # listed entry leads and everything else — the separators included — keeps its place.
    assert_equal "tasks", col["order"].first
    refute_includes col["order"], "publish"
    assert_equal [ "sheets", tk(TAB_A), "build_log", tk(TAB_B), key(MODELS) ],
                 col["order"][col["order"].index("sheets"), 5],
                 "only Tasks moved; it left from between build_log and the second tab"
    assert_equal [ "tasks", *(tabbed.draft["panels"].map { |e| e["key"] } - %w[tasks]) ], col["order"]

    assert_equal({ tk(TAB_A) => "Build", tk(TAB_B) => "Downloads" }, col["titles"].slice(tk(TAB_A), tk(TAB_B)))
    refute col["widths"].key?(tk(TAB_A)), "a tab has no width; `widths` must be built from the entries that do"
    refute_includes col["hidden"], tk(TAB_A), "a tab cannot be hidden"
    refute col["intros"].key?(tk(TAB_A)), "a tab has no intro"
  end

# --- weight added after review (2026-09-09): an unknown id, an id of another kind, whitespace, the label

test "a tab whose id names nothing here is created, and an id naming a panel never converts it" do
r = tabbed.parse("layout: 1\npanels:\n  - tab: Ghost\n    id: ffffffffffff\n  - tab: Files\n    id: attachments\n  - panel: attachments\n")
assert r.ok?, r.errors.inspect
created = r.draft["panels"].select { |e| e["kind"] == "tab" && e["key"].start_with?("tab:new-") }
assert_equal %w[Ghost Files], created.map { |e| e["name"] }, "both ids are foreign to this page, so both create"
refute_includes r.draft["panels"].map { |e| e["key"] }, "tab:ffffffffffff", "a foreign key is never stored"
files = entry(r, "attachments")
refute files.key?("kind"), "Files is still a panel"
end

test "a tab name collapses whitespace before the length check, and a repeated tab is named as a tab" do
r = tabbed.parse("layout: 1\npanels:\n  - tab: \"  Build   Log \"\n    id: #{TAB_A}\n")
assert r.ok?, r.errors.inspect
assert_equal "Build Log", entry(r, tk(TAB_A))["name"]

raw31 = "x" * 15 + "  " + "y" * 14
assert_equal 31, raw31.length
r = tabbed.parse("layout: 1\npanels:\n  - tab: \"#{raw31}\"\n")
assert r.ok?, "31 raw characters that collapse to 30 are within the cap: #{r.errors.inspect}"

r = tabbed.parse("layout: 1\npanels:\n  - tab: Build\n    id: #{TAB_A}\n  - tab: build\n")
assert_equal [ "Entry 2 names the tab a second time." ], r.errors
end
end
