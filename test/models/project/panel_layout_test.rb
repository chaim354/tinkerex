require "test_helper"

# How a project's panels are arranged: Project::PanelLayout.layout_for and the Layout it returns. Pure
# arithmetic over the stored `panels` column, so it needs no library on disk and no port on any of
# the three legs.
class ProjectPanelLayoutTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "pk-#{SecureRandom.hex(4)}@example.com",
                         confirmed_at: Time.current, omniauth_signup: true)
    @project = @user.projects.create!(name: "Sample")
  end

  # --- the default --------------------------------------------------------------------------

  # Every panel has a label, or the chooser and the headings have nothing to say.
  test "every panel has a label" do
    assert_equal Project::PANELS.to_set, Project::PANEL_LABELS.keys.to_set
  end

  # ONE DEFAULT LAYOUT (2026-12-11, project kinds went): a page whose layout was never saved shows
  # Project::PANELS in its own order, nothing hidden, README first.
  test "a project with no stored layout shows the panels in PANELS order with nothing hidden" do
    [ nil, {} ].each do |overrides|
      layout = Project::PanelLayout.layout_for(overrides:)

      assert_equal Project::PANELS, layout.order, overrides.inspect
      assert_equal [], layout.hidden, overrides.inspect
      assert_equal Project::PANELS, layout.visible, overrides.inspect
      assert_equal "readme", layout.order.first, overrides.inspect
    end
  end

  # --- the overrides ------------------------------------------------------------------------

  test "an override's order wins, and a panel it does not name keeps its default place" do
    layout = Project::PanelLayout.layout_for(overrides: { "order" => %w[tasks build_log] })

    assert_equal %w[tasks build_log], layout.order.first(2)
    assert_equal Project::PANELS.sort, layout.order.sort,
                 "a key the override did not name must be appended, never dropped"
  end

  test "an override's hidden set is what is hidden, and one that names no hidden key hides nothing" do
    assert_equal %w[tasks], Project::PanelLayout.layout_for(overrides: { "hidden" => %w[tasks] }).hidden
    assert_equal [], Project::PanelLayout.layout_for(overrides: { "order" => %w[tasks] }).hidden
  end

  # THE READ IS TOTAL. The column is JSON nothing validates on the way in (the v1 API, a console,
  # a later migration), and an unknown key reaches `render "projects/#{key}"` as a MissingPartial
  # — a 500 on the maker's own page. Filtering here is the guard that cannot be bypassed.
  test "garbage in the column is filtered, never raised on" do
    [ nil, {}, "nonsense", [], { "order" => "notalist" },
      { "order" => %w[attachments ../../etc/passwd tasks], "hidden" => %w[bom nope] } ].each do |junk|
      layout = Project::PanelLayout.layout_for(overrides: junk)
      assert_equal Project::PANELS.sort, layout.order.sort, junk.inspect
      assert_operator Project::PANELS.to_set, :superset?, layout.hidden.to_set, junk.inspect
    end
  end

  test "the three always-shown panels cannot be hidden by an override" do
    layout = Project::PanelLayout.layout_for(overrides: { "hidden" => Project::PANELS })

    Project::PanelLayout::ALWAYS.each { |key| assert layout.visible?(key), key }
  end

  # --- folders are not panels -----------------------------------------------------------------
  #
  # A folder is a row of the Files section. A `folder:<id>` key stored while folders were panels is
  # outside the vocabulary and drops out of every map on the read, like any unknown key, so the
  # page never hands `render` a key with no partial behind it.
  test "a stored folder key drops out of order, hidden, widths, titles and intros" do
    gone = "folder:d-models"
    layout = Project::PanelLayout.layout_for(
      overrides: { "order" => [ "attachments", gone, "sheets" ], "hidden" => [ gone, "tasks" ],
                   "widths" => { gone => "full" }, "titles" => { gone => "Prints" }, "intros" => { gone => "Y" } }
    )

    refute_includes layout.order, gone
    assert_equal %w[tasks], layout.hidden
    refute layout.widths.key?(gone)
    refute layout.titles.key?(gone)
    refute layout.intros.key?(gone)
    assert_equal %w[attachments sheets], layout.order.first(2)
    assert_equal Project::PANELS.sort, layout.order.sort
  end

  test "a stored views map is ignored on the read: no view is laid out, and every map still reads" do
    layout = Project::PanelLayout.layout_for(
      overrides: { "views" => { "attachments" => "list" }, "hidden" => [ "tasks" ] }
    )

    refute_respond_to layout, :views
    refute_respond_to layout, :view_for
    assert_equal %w[tasks], layout.hidden
  end

  # --- widths, titles, intros (2026-09-09, the page editor; spec §3) -------------------------

  # FILES HOLDS EVERY FOLDER, SO IT IS FULL BY DEFAULT, like the README; every other panel is half.
  test "default_width: Files and the README are full, every other panel half" do
    %w[build_log tasks bom wiring releases sheets calculations].each do |k|
      assert_equal "half", Project::PanelLayout.default_width(k), k
    end
    assert_equal "full", Project::PanelLayout.default_width("readme")
    assert_equal "full", Project::PanelLayout.default_width("attachments")
    assert_equal "full", Project::PanelLayout.default_width(:attachments)
    assert_nil Project::PanelLayout.default_width(tk(TAB_A))
  end

  test "with no stored width Files is full, and a stored half, for Files or another panel, is honoured" do
    assert_equal "full", Project::PanelLayout.layout_for(overrides: nil).width_for("attachments")
    layout = Project::PanelLayout.layout_for(overrides: { "widths" => { "readme" => "half", "tasks" => "full" } })
    assert_equal "full", layout.width_for("attachments"), "Files falls through to its default"
    assert_equal "half", layout.width_for("readme"), "a stored half wins over a full default"
    assert_equal "full", layout.width_for("tasks")
    assert_equal "half", Project::PanelLayout.layout_for(overrides: { "widths" => { "attachments" => "half" } })
                                             .width_for("attachments"), "a maker may still choose half for Files"
  end

  test "width_for answers the stored width, else the default, and filters junk" do
    layout = Project::PanelLayout.layout_for(
      overrides: { "widths" => { "tasks" => "full", "sheets" => "full", "wiring" => "wide",
                                 "nope" => "full", :bom => :full } }
    )

    assert_equal "full", layout.width_for("tasks")
    assert_equal "full", layout.width_for("sheets")
    assert_equal "full", layout.width_for(:bom), "symbol keys and values are stringified"
    assert_equal "half", layout.width_for("wiring"), "a value outside WIDTHS falls back to the default"
    refute layout.widths.key?("nope"), "a key outside the vocabulary is dropped"
  end

  test "titles and intros are plain one-line text, capped, and blank means absent" do
    long = "x" * 100
    layout = Project::PanelLayout.layout_for(
      overrides: { "titles" => { "build_log" => "  Prints ", "tasks" => "", "nope" => "Gone", "bom" => long },
                   "intros" => { "build_log" => "Line one\nline two", "sheets" => "   " } }
    )

    assert_equal "Prints", layout.title_for("build_log", "Log")
    assert_equal "To-dos", layout.title_for("tasks", "To-dos"), "an empty title is no title"
    assert_equal "Prints", layout.titles["build_log"]
    refute layout.titles.key?("nope")
    assert_equal Project::PanelLayout::TITLE_MAX, layout.title_for("bom", "BOM").length
    assert_equal "Line one line two", layout.intro_for("build_log"), "newlines collapse to one line"
    assert_nil layout.intro_for("sheets")
    assert_nil layout.intro_for("tasks")
  end

  test "junk in widths, titles and intros is filtered rather than raised on" do
    layout = Project::PanelLayout.layout_for(overrides: { "widths" => "full", "titles" => [ 1 ], "intros" => 7 })
    assert_equal({}, layout.widths)
    assert_equal({}, layout.titles)
    assert_equal({}, layout.intros)
  end

  # PUBLISH LEFT THE PAGE (2026-10-26, the edit area; spec 2026-10-26-project-edit-area §4): its
  # settings are the Publishing tab now, so it is no longer a panel. A stored order the editor
  # wrote before then still names it, and must read as if it did not — the same totality every
  # other stale key here gets, not a special case.
  test "a stored order naming the retired publish panel reads without it" do
    layout = Project::PanelLayout.layout_for(overrides: { "order" => %w[publish tasks attachments],
                                                        "titles" => { "publish" => "Share" } })

    refute_includes layout.order, "publish"
    refute layout.titles.key?("publish")
    refute_includes Project::PANELS, "publish"
    refute_includes Project::PanelLayout::ALWAYS, "publish"
    assert_equal Project::PANELS.sort, layout.order.sort
  end

  # --- retired block keys (2026-12-11) ----------------------------------------------------------

  # Content blocks left the page and DropProjectBlocks stripped their keys from every stored
  # layout, but `panels` is a JSON column nothing validates on the way in: a `block:` key written
  # later by a console or an old client must drop out of every map, never reach the render.
  test "a stored block key is not vocabulary and drops out of every map" do
    gone = "block:aaaaaaaaaaaa"
    layout = Project::PanelLayout.layout_for(overrides: { "order" => [ gone, "attachments" ], "hidden" => [ gone ],
                                                        "widths" => { gone => "half" }, "titles" => { gone => "Why" } })
    refute_includes layout.order, gone
    refute_includes layout.hidden, gone
    refute layout.widths.key?(gone)
    refute layout.titles.key?(gone)
  end

  # --- tabs (2026-09-09; spec §3) --------------------------------------------------------------

  def tk(hex) = Project::PanelLayout.tab_key(hex)

  TAB_A = "3f9a1b2c4d5e".freeze
  TAB_B = "a0c4d8e2f611".freeze

  test "tab keys read off the stored order join the vocabulary, keep their names, and nothing else applies to them" do
    l = Project::PanelLayout.layout_for(overrides: {
      "order" => [ "attachments", "sheets", tk(TAB_A), "build_log", "tasks", tk(TAB_B), "releases", "publish" ],
      "titles" => { tk(TAB_A) => "Build", tk(TAB_B) => "Downloads" },
      "hidden" => [ tk(TAB_A), "tasks" ], "widths" => { tk(TAB_A) => "half" },
      "intros" => { tk(TAB_A) => "no" } })

    assert_equal [ tk(TAB_A), tk(TAB_B) ], l.tabs
    assert l.tab?(tk(TAB_A))
    refute l.tab?("attachments")
    assert_equal "Build", l.tab_name_for(tk(TAB_A))
    assert_equal %w[tasks], l.hidden, "a tab cannot be hidden; the stray entry is dropped"
    assert_empty l.widths.keys & l.tabs
    assert_empty l.intros.keys & l.tabs
    assert_nil l.width_for(tk(TAB_A))
  end

  test "a tab key with no name reads as Tab, and a malformed or ninth tab key is dropped from the order" do
    nine = (1..9).map { |i| tk(format("%012x", i)) }
    l = Project::PanelLayout.layout_for(overrides: {
      "order" => [ "attachments", *nine, "tab:short", "tab:new-1", "sheets", "publish" ] })

    assert_equal "Tab", l.tab_name_for(nine.first)
    assert_equal nine.first(8), l.tabs, "the cap holds on read too"
    refute_includes l.order, "tab:short"
    refute_includes l.order, "tab:new-1", "a browser placeholder is never vocabulary"
  end

  test "groups splits at the tabs, drops Publish, keeps an empty top group, and slugs the names" do
    l = Project::PanelLayout.layout_for(overrides: {
      "order" => [ tk(TAB_A), "attachments", "sheets", tk(TAB_B), "tasks", "publish" ],
      "titles" => { tk(TAB_A) => "Build log & notes", tk(TAB_B) => "Downloads" }, "hidden" => %w[tasks] })

    # THE PANELS THE STORED ORDER DOES NOT NAME KEEP THEIR DEFAULT PLACE, which is after `tasks`,
    # so they land in the LAST tab's group rather than in none — the same rule the overrides
    # section above pins, read through `groups`. Publish is in no group whatever the order says.
    tail = Project::PANELS - %w[attachments sheets tasks publish]
    g = l.groups
    assert_equal [], g.top
    assert_equal [ [ tk(TAB_A), "Build log & notes", "build-log-notes", %w[attachments sheets] ],
                   [ tk(TAB_B), "Downloads", "downloads", tail ] ],
                 g.tabs.map { |t| [ t.key, t.name, t.slug, t.keys ] }
    refute_includes g.tabs.last.keys, "publish", "Publish is pinned below the tabs, never inside one"
    every = l.groups(l.order)
    assert_equal [ "tasks", *tail ], every.tabs.last.keys, "groups(order) includes hidden panels"

    plain = Project::PanelLayout.layout_for(overrides: nil)
    assert_equal plain.visible - %w[publish], plain.groups.top
    assert_empty plain.groups.tabs
  end

  test "a slug that is empty or shared falls back to the key" do
    keys = [ tk(TAB_A), tk(TAB_B), tk("0123456789ab") ]
    assert_equal [ TAB_A, TAB_B, "0123456789ab" ], Project::PanelLayout.tab_slugs(keys, [ "日本語", "Build!", "build?" ])
    assert_equal %w[build downloads a], Project::PanelLayout.tab_slugs(keys, %w[Build Downloads a])
  end

  test "Project#visible_panels never hands a caller a tab key" do
    project = @user.projects.create!(name: "Tabbed", panels: { "order" => [ "attachments", tk(TAB_A), "sheets", "publish" ], "titles" => { tk(TAB_A) => "Build" } })
    refute_includes project.visible_panels, tk(TAB_A)
    assert_includes project.panel_layout.visible, tk(TAB_A), "the layout itself keeps it: it is the pages' reader"
  end

# --- weight added after review (2026-09-09): the key's shape, the cap under a repeat, the middle tab

test "a tab key is exactly tab: plus twelve lowercase hex characters; anything else is not vocabulary" do
good = tk("0123456789ab")
bad = [ "tab:0123456789AB", "tab:0123456789abc", "tab:0123456789a", " tab:0123456789ab", "tab:0123456789ab ", "tabs:0123456789ab" ]
l = Project::PanelLayout.layout_for(overrides: { "order" => [ "attachments", good, *bad, "publish" ] })
assert_equal [ good ], l.tabs
assert_empty l.order & bad
end

test "a tab key repeated in the stored order counts once against the cap" do
eight = (1..8).map { |i| tk(format("%012x", i)) }
l = Project::PanelLayout.layout_for(
                                  overrides: { "order" => [ "attachments", eight[0], eight[0], *eight[1..], "sheets", "publish" ] })
assert_equal eight, l.tabs, "the repeat must not eat the eighth distinct tab's slot"
end

test "groups keeps a non-empty top group beside the tabs, and an empty tab between two others stays empty" do
l = Project::PanelLayout.layout_for(overrides: {
  "order" => [ "attachments", "sheets", tk(TAB_A), tk(TAB_B), "tasks", "publish" ],
  "titles" => { tk(TAB_A) => "Empty", tk(TAB_B) => "Build" } })
g = l.groups
assert_equal %w[attachments sheets], g.top
tail = Project::PANELS - %w[attachments sheets tasks publish]
assert_equal [ [ tk(TAB_A), [] ], [ tk(TAB_B), [ "tasks", *tail ] ] ], g.tabs.map { |t| [ t.key, t.keys ] }
end
end
