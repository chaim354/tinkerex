# The application shell's server-side state (spec §5): which rail section this request belongs
# to, and the two cookies the layout renders into the first byte of HTML so there is no flash of
# the wrong theme and no inline script — the CSP nonces script-src (§14e), and a script that
# runs before paint is exactly the kind of thing not to add.
module ShellHelper
  THEMES = %w[light dark system].freeze

  # controller_path's FIRST segment, so projects/tasks, models/print_runs and tools/addons all
  # resolve to their family — or, for an entry holding a "/", the WHOLE controller path, so one
  # controller can join a section its first segment does not name (users/registrations below). A
  # controller not listed here lights nothing, which is correct for Devise's signed-out pages (they
  # render without the rail anyway).
  SECTIONS = {
    # The onboarding wizard (2026-11-09) is Recent's own flow — the page it opens from — so it lights Recent.
    "home" => %w[home welcome],
    "files" => %w[files library_children library_folders notes repo_commits repo_head_blobs repo_histories],
    "models" => %w[models],
    "projects" => %w[projects],
    "inventory" => %w[inventory_items suppliers locations],
    "tools" => %w[tools],
    "trash" => %w[trash],
    # The hub and its own children (settings/tags, settings/shelves, settings/library) light the
    # rail FOOT's Settings link, not a rail item — through this one entry, because the key is the
    # controller path's first segment and every one of them is `settings/…`.
    #
    # SUPPLIERS AND LOCATIONS STILL LIGHT THE SECTION THEY SERVE — and since 2026-09-10 the URL
    # agrees, which is the whole point of that move. They lived at `/settings/*` while this map lit
    # Inventory, so clicking Settings landed a maker on a page where Settings went dark and something
    # else was highlighted: `/inventory/suppliers` and `/inventory/locations` now read like what they
    # are, and the old paths 301 (config/routes.rb) and must keep doing so.
    # /settings/shelves is the Shelves page (2026-10-20: the folders filed into inside each
    # project), a setting like its siblings, so `shelves` names no section of its own.
    #
    # THE ACCOUNT PAGE (Devise's registrations#edit, /users/edit) IS A SETTINGS PAGE: the hub links
    # to it, so it lights Settings rather than nothing (UX audit F1). By its whole path, not `users`:
    # the other users/* controllers are Devise's signed-out doors, which have no rail to light.
    "settings" => %w[settings users/registrations],
    # /help lights the rail foot's Help, as the hub lights Settings: a page the rail links to must
    # not render with nothing lit (design-system.md rule 8).
    "help" => %w[help]
  }.freeze

  ICON_PATHS = {
    # A clock for Recent (slice 6), the root page's link in the sidebar and the tab bar. The page's
    # sidebar KEY is still [:home] (sidebar_current) — only the label and the drawing changed.
    recent: "M8 2a6 6 0 1 0 0 12A6 6 0 0 0 8 2zM8 5v3l2 1.5",
    files: "M2 4h5l2 2h5v7H2z",
    models: "M8 2l6 3v6l-6 3-6-3V5z M2 5l6 3 6-3 M8 8v6",
    # The Laser, CNC and Design places (2026-12-08), drawn in the same stroke as their neighbours.
    # Laser: the head, its beam down to the work, and two sparks off the cut.
    laser: "M5 1.5h6v3.5H5z M8 5v7.5 M2 13.5h12 M6.5 12L5 10.5 M9.5 12l1.5-1.5",
    # CNC: the spindle's collar and nut, and a fluted end mill to its tip.
    cnc: "M4.5 1.5h7v3h-7z M6 4.5h4v2H6z M7 6.5v6l1 2 1-2v-6 M7 9l2-1 M7 11.5l2-1",
    # Design: a pen nib, the vector tool's mark, with its breather hole and slit.
    design: "M5.5 2h5L12 7l-4 7-4-7z M8 8v.01 M8 9.75v3",
    projects: "M2 3h12v10H2z M6 3v10 M10 3v10",
    inventory: "M2 5h12v8H2z M2 5l2-3h8l2 3 M6 8h4",
    tools: "M10.5 2.5a3.5 3.5 0 0 0-3.2 4.9L2 12.7 3.3 14l5.3-5.3a3.5 3.5 0 0 0 4.9-3.2L11.6 7.4 9.6 6.4l1.9-1.9z",
    trash: "M3 4h10 M6 4V2.5h4V4 M4.5 4l.8 9.5h5.4L11.5 4 M7 7v4.5 M9 7v4.5",
    search: "M7 2.5a4.5 4.5 0 1 0 0 9 4.5 4.5 0 0 0 0-9z M10.5 10.5L14 14",
    theme: "M8 2a6 6 0 0 0 0 12V2z M8 2a6 6 0 1 1 0 12",
    collapse: "M3 8h10 M7 4L3 8l4 4",
    # The top bar's Back (2026-11-24): an arrow pointing left. Its own key although the drawing is
    # `collapse`'s, because shell.css mirrors that one when the rail is collapsed.
    back: "M13 8H3 M7 4L3 8l4 4",
    settings: "M8 5a3 3 0 1 0 0 6 3 3 0 0 0 0-6z M8 1.5v2 M8 12.5v2 M1.5 8h2 M12.5 8h2 M3.4 3.4l1.4 1.4 M11.2 11.2l1.4 1.4 M3.4 12.6l1.4-1.4 M11.2 4.8l1.4-1.4",
    # A door and an arrow leaving it, for the rail foot's Sign out (slice 7): collapsed, the foot
    # draws icons only, and a bare-text button wrapped "Sign out" onto two lines in a 40px column.
    sign_out: "M6 3H3v10h3 M10 5l3 3-3 3 M13 8H7",
    # A question mark in Recent's own circle, for the rail foot's Help (onboarding, 2026-10-13). The
    # hook is r1.6 and the dot sits a full pixel below the stem, so at 16px it reads as a "?" rather
    # than a blot; the dot is a .01 segment because a zero-length one draws nothing in some engines.
    help: "M8 2a6 6 0 1 0 0 12A6 6 0 0 0 8 2z M6.4 5.9a1.6 1.6 0 1 1 2.73 1.13c-.4.4-1.13.72-1.13 1.27v.35 M8 11.35v.01",
    # A page with a folded corner and two lines: a file's note-count badge (slice 7), which drew
    # the last emoji in the interface (test/no_emoji_test.rb). The count and its title stay.
    note: "M3 2h7l3 3v9H3z M5 7h6 M5 10h6",
    # A calculator: the body, its display, and two rows of keys drawn as dots (.01 segments, the help
    # icon's trick for a dot that draws in every engine). The rail's pinned Calculator link and the
    # Tools card (2026-10-21).
    calculator: "M4 1.5h8v13H4z M6 4h4v2.5H6z M6.25 9.5v.01 M8 9.5v.01 M9.75 9.5v.01 M6.25 12v.01 M8 12v.01 M9.75 12v.01",
    # Three bars, for the phone tab bar's fifth tab, More (UX audit A1): the sheet holding every rail
    # destination the four tabs do not carry. Bars, not three dots, because a 1.5px stroke draws a
    # dot too small to read at 16px.
    more: "M2.5 4h11 M2.5 8h11 M2.5 12h11",
    # A person, for the More sheet's Account item: a head and shoulders.
    account: "M8 2.5a2.75 2.75 0 1 0 0 5.5 2.75 2.75 0 0 0 0-5.5z M2.5 14c.6-2.9 2.8-4.5 5.5-4.5s4.9 1.6 5.5 4.5"
  }.freeze

  # An unknown or absent cookie is the default, LIGHT ("Paper") since the 2026-10-08 redesign: the
  # library is mostly opaque white renders, and a paper page frames them where a dark one framed
  # white squares. The cookie is client-written (theme_controller.js) and is never trusted for
  # anything but this enum.
  def ui_theme
    value = cookies[:theme].to_s
    THEMES.include?(value) ? value : "light"
  end

  # THE RAIL COOKIE HAS THREE STATES, AND ABSENT IS ONE OF THEM. Absent (or junk) follows the width:
  # the full rail from 1100px, the icon rail below. `collapsed` and `expanded` are the maker's own
  # choice from the Collapse button, and an explicit choice beats the width default, so `expanded`
  # keeps the full rail at 1024px too (UX audit A2) — the button did nothing there before, because
  # the viewport's media query set the track whatever the cookie said. Below 720px there is no rail.
  def rail_collapsed? = cookies[:rail] == "collapsed"
  def rail_expanded? = cookies[:rail] == "expanded"

  # IS THIS A PUBLIC SURFACE? `respond_to?` because a public controller stands on
  # ActionController::Base and Devise's own pages have neither helper. Extracted from
  # #shell_signed_in? (stage 4, S4-5) so the LAYOUT can ask it directly for the visitor's header
  # without a second copy of the `respond_to?` dance — and so the ORDER argument below stays in one
  # place. One definition, read by both, is what keeps the header and the shell from disagreeing
  # about which surface this is.
  def public_shell? = respond_to?(:public_surface?) && public_surface?

  # The signed-in shell (rail, tab bar) renders for a signed-in user on
  # every page EXCEPT a public one, which renders what a visitor sees (Public::BaseController, stage
  # 3, S3-4). `respond_to?` on both halves because a public controller stands on
  # ActionController::Base and has neither helper — and Devise's own pages have no
  # `public_surface?`.
  # THE PUBLIC CHECK COMES FIRST, AND THE ORDER IS LOAD-BEARING RATHER THAN A STYLE CHOICE:
  # `user_signed_in?` is Warden's, so asking it AT ALL reads the session cookie and resolves a
  # user — which is precisely what a public request must not do. Short-circuiting on
  # `public_surface?` means a visitor's request never touches Warden; the boolean result is
  # identical either way, so nothing but the invariant tells the two orders apart.
  def shell_signed_in?
    return false if public_shell?

    respond_to?(:user_signed_in?) && user_signed_in?
  end

  # `rail--collapsed` only inside the shell, where it sets the rail's grid TRACK and nothing else
  # (`body.app-shell.rail--collapsed`, shell.css). The icon rail itself is a container query on
  # `.rail`, so no rule keyed on this class reaches the `.brand` the auth card renders. Until F-S20-1
  # its rules were descendant selectors (`.rail--collapsed .brand-name`), and a user who collapsed
  # the rail and signed out landed on a sign-in card with its wordmark hidden (found in review,
  # 2026-09-04).
  #
  # READS `shell_signed_in?`, NOT `user_signed_in?`, FOR THE SAME REASON THE LAYOUT DOES.
  # `body.app-shell` is a two-column grid whose first column is the rail's width (shell.css); a
  # signed-in owner previewing their own public page renders NO rail, so the class alone would
  # leave an empty rail-wide column and push the whole page off-centre — and at 375px it is what
  # the phone sweep's `scrollWidth <= innerWidth` assertion would catch.
  #
  # `rail--expanded` is the other explicit choice, and it too sets only the track: it exempts the
  # body from the ≤1099px media query's narrow track (shell.css), and the icon rail follows the width.
  def body_classes
    signed_in = shell_signed_in?
    classes = []
    classes << "app-shell" if signed_in
    classes << "rail--collapsed" if signed_in && rail_collapsed?
    classes << "rail--expanded" if signed_in && rail_expanded?
    classes.join(" ")
  end

  def rail_section
    head = controller_path.split("/").first
    SECTIONS.find { |_key, heads| heads.include?(head) || heads.include?(controller_path) }&.first
  end

  # --- The places sidebar (structural redesign spec §4.1, slice 2). Each list is ONE query
  # whatever it holds, so no page's query count grows with projects or pins
  # (page_query_budget_test.rb). Memoised per request: the sidebar and the tab bar both read them.
  SIDEBAR_PROJECTS = 8

  def sidebar_projects
    @sidebar_projects ||= current_user.maker_projects.where.not(status: "archived")
                                      .order(updated_at: :desc).limit(SIDEBAR_PROJECTS).to_a
  end

  # [pin, folder name] for each pin whose folder is LIVE, in pinned order. A tombstoned folder's pin
  # is skipped here and kept in the table, so restoring the folder restores the pin (Maker::Pin).
  def sidebar_pins
    @sidebar_pins ||= begin
      pins = current_user.maker_pins.ordered.to_a
      names = current_user.nodes.present.where(node_id: pins.map(&:node_id), kind: "dir")
                          .pluck(:node_id, :name).to_h
      pins.filter_map { |pin| [ pin, names[pin.node_id] ] if names.key?(pin.node_id) }
    end
  end

  # Inventory earns its sidebar entry once it is used — or while the maker is standing in it, so the
  # page they are on is never one with no lit link.
  # Memoised like the two lists above: the rail and the phone's More sheet both ask.
  def sidebar_inventory?
    return @sidebar_inventory if defined?(@sidebar_inventory)

    @sidebar_inventory = rail_section == "inventory" || current_user.maker_inventory_items.exists?
  end

  # THE ONE ANSWER TO "WHICH LINK IS LIT", so exactly one is. A key, compared by sidebar_aria:
  #   [:home] [:library] [:pin, node_id] [:project, id] [:all_projects] [:models] [:inventory]
  #   [:tools] [:tool, key] [:trash] [:settings] [:help] [:place, key]
  # The Library's 3D models view (`files/models`) lights [:models], not Library, though its section
  # is files (slice 5). The Laser, CNC and Design places (`files/places`, 2026-12-08) light their own
  # link the same way, keyed by the place.
  # On the Files page AND a file's own page the DEEPEST pinned folder on the breadcrumb wins over
  # Library (`@crumbs` is the folder chain FilesController#index and #show both build; absent
  # elsewhere, where Library lights). On a project page the project's own
  # link wins, unless it is older than the eight listed — then All projects, never nothing.
  def sidebar_current
    @sidebar_current ||=
      case rail_section
      when "home" then [ :home ]
      when "files"
        # The Library's 3D models VIEW lights its own place, not Library (slice 5). Only one link is lit.
        if controller_path == "files/models"
          [ :models ]
        elsif controller_path == "files/places"
          # The controller resolved the place from the route, so the key is a real one or the page 404'd.
          [ :place, @place.key ]
        else
          pinned = sidebar_pins.map { |pin, _| pin.node_id }
          deepest = Array(@crumbs).map(&:node_id).reverse.find { |id| pinned.include?(id) }
          deepest ? [ :pin, deepest ] : [ :library ]
        end
      when "projects"
        id = @project&.id
        id && sidebar_projects.any? { |p| p.id == id } ? [ :project, id ] : [ :all_projects ]
      when "models" then [ :models ]
      when "inventory" then [ :inventory ]
      when "tools"
        # A PINNED ADDON'S OWN PAGE LIGHTS ITS PINNED LINK, as a pinned folder beats Library. The
        # calculator never lights: it is a modal over the page, not a page. The Material estimate is
        # a page and lights the same way.
        key = params[:key].to_s if controller_path == "tools/addons"
        key = Maker::ToolPins::MATERIAL if %w[tools/materials tools/material_measurements].include?(controller_path)
        key && key != Maker::ToolPins::CALCULATOR && current_user.tool_pins.pinned?(key) ? [ :tool, key ] : [ :tools ]
      when "trash" then [ :trash ]
      when "settings" then [ :settings ]
      when "help" then [ :help ]
      end
  end

  def sidebar_aria(key) = sidebar_current == key ? "page" : nil

  # THE RIGHT-CLICK MENU ON A TOOL (toolmenu_controller.js): the card in the Tools gallery, or the
  # tool's pinned link in the rail. The server writes the URL and the state, so the menu says what a
  # click DOES ("Pin to sidebar" / "Unpin from sidebar") and never assembles a path. Merged into a
  # link's own `data:` by the caller, which is why `extra` exists (the calculator's opener).
  def tool_menu_data(key, label, extra = {})
    pinned = current_user.tool_pins.pinned?(key)
    { action: "contextmenu->toolmenu#open", tool_pin_url: tools_pin_path(key), tool_pinned: pinned.to_s,
      tool_name: label }.merge(extra)
  end

  # IN THE ICON RAIL (collapsed, or below 1100px without the `expanded` cookie) A PINNED ADDON'S LINK
  # HIDES WITH ITS LABEL (shell.css), so a lit one would leave the rail with nothing lit to see: they
  # all wear the Tools glyph, so icons alone could not tell them apart, and Tools carries the mark
  # there instead. A CLASS, never aria-current, so the markup still lights exactly one link;
  # shell.css draws it only in the icon rail.
  #
  # PROJECTS AND PINNED FOLDERS NO LONGER NEED THIS (UX audit A2): the icon rail draws each as a
  # monogram tile (`rail_monogram`), so the lit one stays visible and carries the mark itself. They
  # used to hide too, and the eight projects and every pin simply vanished at 1024px.
  def sidebar_family_lit?(family) = { tool: :tools }[sidebar_current&.first] == family

  # A project's or a pinned folder's face in the icon rail: the first letter or digit of its name, in
  # a tile. aria-hidden, because the link's `title` (the full name) is its accessible name there —
  # the label beside it is display:none in the icon rail and names nothing. A name with no letter
  # or digit at all falls back to a middle dot rather than drawing whatever symbol it starts with
  # (the interface draws no emoji, design-system.md rule 13).
  #
  # THE LETTER IS DRAWN FROM AN ATTRIBUTE (`::before { content: attr(data-monogram) }`, shell.css),
  # NEVER A TEXT NODE: the link's text must stay exactly the name, which is what every lit-link
  # assertion reads, and a text node would have made "Desk Lamp" read "DDesk Lamp".
  def rail_monogram(name)
    tag.span(class: "rail-monogram", "aria-hidden": "true",
             data: { monogram: name.to_s[/[[:alnum:]]/]&.upcase || "·" })
  end

  # The phone tab bar: four destinations, each lit by the same answer the sidebar uses. The fifth
  # tab, More, is `tabbar_more_links`.
  def tabbar_links
    current = sidebar_current&.first
    [
      # Recent, the root page (slice 6): labelled and drawn as Recent, lit by the [:home] key.
      [ "Recent", root_path, :recent, current == :home ],
      # The 3D models view is a Library view; the bar has no place of its own for it. The same key
      # lights the model pages ModelsController still serves. The Laser, CNC and Design places are
      # Library views too, and light it the same way.
      [ "Library", files_path, :files, %i[library pin models place].include?(current) ],
      [ "Projects", projects_path, :projects, %i[project all_projects].include?(current) ],
      [ "Tools", tools_path, :tools, %i[tools tool].include?(current) ]
    ]
  end

  # THE PHONE TAB BAR'S FIFTH TAB (UX audit A1). Below 720px the rail is display:none, so every rail
  # destination the four tabs above do not carry lives in a sheet behind "More" — or a phone has no
  # way to Settings, Trash, Help or Sign out at all (the theme control and Sign out are rendered by
  # layouts/_tabbar beside these, being a control and a form rather than places). Lit by the same
  # `sidebar_current` as everything else, so "which link is lit" still has one answer; the More tab
  # itself lights through CSS (`:has()` on a lit item, shell.css), never a second decision here.
  # Inventory follows the rail's own rule (`sidebar_inventory?`). The Account page lights Settings,
  # as it does in the rail (SECTIONS), so its own item here never lights.
  def tabbar_more_links
    current = sidebar_current&.first
    links = []
    links << [ "Inventory", inventory_items_path, :inventory, current == :inventory ] if sidebar_inventory?
    links << [ "Trash", trash_index_path, :trash, current == :trash ]
    links << [ "Settings", settings_path, :settings, current == :settings ]
    links << [ "Account", edit_user_registration_path, :account, false ]
    links << [ "Help", help_path, :help, current == :help ]
    links
  end

  # THE THEME BUTTON NAMES WHAT A CLICK DOES, NOT WHAT IS ON (UX audit A6): "Theme: light" read as a
  # label for the page rather than a control. Keyed by the CURRENT theme, so the rail cycles light ->
  # dark -> system -> light (theme_controller.js#cycle) and each state names its next step. The
  # controller reads this map from the button's `data-theme-actions-value`, so the words live here
  # once rather than in Ruby and JavaScript both.
  THEME_ACTIONS = { "light" => "Switch to dark", "dark" => "Use system theme", "system" => "Switch to light" }.freeze

  def theme_action_label = THEME_ACTIONS.fetch(ui_theme)

  # THE SEARCH SHORTCUT'S HINT, PER PLATFORM (UX audit A7): ⌘K on a Mac, iPhone or iPad and Ctrl+K
  # elsewhere, read from the user agent the way CalculationsHelper#calculator_shortcut reads it.
  # rail_controller.js listens for both chords, so a user agent read wrongly costs a label, never the
  # shortcut; `aria-keyshortcuts` names both, platform-neutrally.
  SEARCH_KEYS = "Control+K Meta+K".freeze

  def search_shortcut
    request.user_agent.to_s.match?(/Macintosh|iPhone|iPad/) ? "⌘K" : "Ctrl+K"
  end

  def rail_icon(name)
    tag.svg(viewBox: "0 0 16 16", class: "rail-icon", "aria-hidden": "true") do
      tag.path(d: ICON_PATHS.fetch(name), fill: "none", stroke: "currentColor",
               "stroke-width": "1.5", "stroke-linejoin": "round", "stroke-linecap": "round")
    end
  end

  # The folder glyph on tiles, list rows, the trash and the folder field: the rail's own `files`
  # path, so a folder looks the same in the nav and in the grid (design system: no emoji in the
  # interface; the 📁 it replaces rendered differently on every OS).
  def folder_glyph
    tag.svg(viewBox: "0 0 16 16", class: "folder-glyph", "aria-hidden": "true") do
      tag.path(d: ICON_PATHS.fetch(:files), fill: "none", stroke: "currentColor",
               "stroke-width": "1.5", "stroke-linejoin": "round", "stroke-linecap": "round")
    end
  end

  # WHOSE A KEPT TOOL IS (lib/kept_tools.js): a tool left within the last 15 minutes is handed back
  # to its page, and the tab outlives a sign-out, so each kept session records this and a page whose
  # marker differs ends it instead of showing it. Only ever compared for equality in the browser. A
  # digest rather than the id, so the markup gains no readable account number; it is not a secret.
  def kept_tool_owner = Digest::SHA256.hexdigest("kept-tools:#{current_user.id}")[0, 16]

  # WHERE THE TOP BAR'S BACK POINTS WHEN THE BROWSER HAS NOTHING OF OURS BEHIND THIS PAGE
  # (2026-11-24; spec docs/superpowers/specs/2026-11-24-back-button-and-kept-tools-design.md). A
  # click normally steps back in the tab's own history (back_controller.js), so this href is what a
  # fresh tab, a bookmark and a browser without JavaScript follow. Three sources, first answer wins:
  # the page the request came from, when it is ours and not this one (ApplicationHelper
  # #back_target_path, whose origin check is the whole reason a client-supplied header may reach an
  # href); one level up, the last link of the page's own breadcrumb; Recent.
  #
  # NIL WHEN THAT ANSWER IS THIS PAGE, which is Recent opened with nothing behind it: the layout
  # then draws the control disabled instead of a link to the page it is on.
  def topbar_back_path
    target = back_target_path(default: breadcrumb_parent_path || root_path)
    target unless target == request.fullpath
  end

  # The last link of the breadcrumb the page handed the top bar, which is its parent place: a
  # file's folder, a tool's gallery, a project's page. Read from the rendered crumbs so no page has
  # to say it twice. A root-relative path or nothing, for #safe_referer_path's reason.
  def breadcrumb_parent_path
    return nil unless content_for?(:crumbs)

    href = Nokogiri::HTML5.fragment(content_for(:crumbs)).css("a[href]").last&.[]("href")
    href if href&.start_with?("/") && !href.start_with?("//")
  end

  # The page's own name for the top bar when it supplies no breadcrumb: the title minus the
  # " — Tinkerex" suffix every page appends.
  def page_title_text
    content_for(:title).to_s.sub(/\s+[—-]\s+Tinkerex\z/, "").presence || "Tinkerex"
  end

  # The browser chrome's colour: Graphite's ground for dark, Paper's for light AND for system,
  # because the server cannot see the OS setting and light is the default.
  def theme_color_hex = ui_theme == "dark" ? "#141512" : "#f4f2ed"

  def color_scheme_meta
    case ui_theme
    when "dark" then "dark"
    when "system" then "light dark"
    else "light"
    end
  end
end
