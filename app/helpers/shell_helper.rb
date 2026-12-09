# The application shell's server-side state: which rail section this request belongs to, and the
# cookies the layout renders into the first byte of HTML, so there is no flash of the wrong theme
# and no inline script. The CSP nonces script-src (§14e); a script that runs before paint is
# exactly what not to add (docs/invariants/design-system.md).
module ShellHelper
  THEMES = %w[light dark system].freeze

  # Keyed on controller_path's first segment, so projects/tasks and tools/addons resolve to their
  # family; an entry holding a "/" matches the whole controller path, so one controller can join a
  # section its first segment does not name. An unlisted controller lights nothing, which is right
  # for Devise's signed-out pages (they have no rail).
  SECTIONS = {
    # The onboarding wizard opens from Recent and is its flow, so it lights Recent.
    "home" => %w[home welcome],
    "files" => %w[files library_children library_folders notes repo_commits repo_head_blobs repo_histories],
    "models" => %w[models],
    "projects" => %w[projects],
    # Suppliers and locations light the Inventory section they serve; their URLs live under
    # /inventory, and the old /settings paths 301 (config/routes.rb) and must keep doing so.
    "inventory" => %w[inventory_items suppliers locations],
    "tools" => %w[tools],
    "trash" => %w[trash],
    # Every `settings/…` controller lights the rail foot's Settings link. The Account page
    # (Devise's registrations#edit) is a settings page too, matched by its whole path, because the
    # other users/* controllers are signed-out doors with no rail.
    "settings" => %w[settings users/registrations],
    # A page the rail links to must not render with nothing lit (design-system.md rule 8).
    "help" => %w[help]
  }.freeze

  ICON_PATHS = {
    # A clock for Recent, the root page. Its sidebar key is still [:home] (sidebar_current).
    recent: "M8 2a6 6 0 1 0 0 12A6 6 0 0 0 8 2zM8 5v3l2 1.5",
    files: "M2 4h5l2 2h5v7H2z",
    models: "M8 2l6 3v6l-6 3-6-3V5z M2 5l6 3 6-3 M8 8v6",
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
    # The top bar's Back. Its own key although the drawing is `collapse`'s, because shell.css
    # mirrors `collapse` when the rail is collapsed.
    back: "M13 8H3 M7 4L3 8l4 4",
    settings: "M8 5a3 3 0 1 0 0 6 3 3 0 0 0 0-6z M8 1.5v2 M8 12.5v2 M1.5 8h2 M12.5 8h2 M3.4 3.4l1.4 1.4 M11.2 11.2l1.4 1.4 M3.4 12.6l1.4-1.4 M11.2 4.8l1.4-1.4",
    # A door and an arrow leaving it, for Sign out: the collapsed rail foot draws icons only.
    sign_out: "M6 3H3v10h3 M10 5l3 3-3 3 M13 8H7",
    # A question mark in Recent's circle, for Help. The dot is a .01 segment because a zero-length
    # one draws nothing in some engines.
    help: "M8 2a6 6 0 1 0 0 12A6 6 0 0 0 8 2z M6.4 5.9a1.6 1.6 0 1 1 2.73 1.13c-.4.4-1.13.72-1.13 1.27v.35 M8 11.35v.01",
    # A page with a folded corner, for a file's note-count badge (no emoji, test/no_emoji_test.rb).
    note: "M3 2h7l3 3v9H3z M5 7h6 M5 10h6",
    # A calculator: body, display, and two rows of keys as .01-segment dots.
    calculator: "M4 1.5h8v13H4z M6 4h4v2.5H6z M6.25 9.5v.01 M8 9.5v.01 M9.75 9.5v.01 M6.25 12v.01 M8 12v.01 M9.75 12v.01",
    # Three bars for the phone tab bar's More. Bars, not dots: a 1.5px dot is unreadable at 16px.
    more: "M2.5 4h11 M2.5 8h11 M2.5 12h11",
    # A person, for the More sheet's Account item: a head and shoulders.
    account: "M8 2.5a2.75 2.75 0 1 0 0 5.5 2.75 2.75 0 0 0 0-5.5z M2.5 14c.6-2.9 2.8-4.5 5.5-4.5s4.9 1.6 5.5 4.5"
  }.freeze

  # An unknown or absent cookie is the default, light. The cookie is client-written
  # (theme_controller.js) and trusted for nothing but this enum.
  def ui_theme
    value = cookies[:theme].to_s
    THEMES.include?(value) ? value : "light"
  end

  # The rail cookie has three states, and absent is one. Absent (or junk) follows the width: the
  # full rail from 1100px, the icon rail below. `collapsed` and `expanded` are the maker's explicit
  # choice and beat the width default. Below 720px there is no rail.
  def rail_collapsed? = cookies[:rail] == "collapsed"
  def rail_expanded? = cookies[:rail] == "expanded"

  # Is this a public surface? `respond_to?` because a public controller stands on
  # ActionController::Base and Devise's pages have neither helper. One definition for the layout and
  # #shell_signed_in?, so the header and the shell cannot disagree about which surface this is.
  def public_shell? = respond_to?(:public_surface?) && public_surface?

  # The signed-in shell (rail, tab bar) renders for a signed-in user on every page except a public
  # one, which renders what a visitor sees.
  #
  # The public check comes first, and the order is load-bearing: asking `user_signed_in?` at all
  # reads the session cookie and resolves a user through Warden, which a public request must never
  # do (§14d). The boolean is identical either way, so only the invariant tells the orders apart.
  def shell_signed_in?
    return false if public_shell?

    respond_to?(:user_signed_in?) && user_signed_in?
  end

  # `rail--collapsed` only inside the shell, where it sets the rail's grid track and nothing else;
  # the icon rail is a container query on `.rail`, so no rule keyed on this class reaches the auth
  # card's `.brand`.
  #
  # Reads `shell_signed_in?`, not `user_signed_in?`: an owner previewing their own public page
  # renders no rail, and `app-shell` alone would leave an empty rail-wide column and push the page
  # off-centre.
  #
  # `rail--expanded` also sets only the track, exempting the body from the narrow-width track.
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

  # The places sidebar. Each list is one query whatever it holds, so no page's query count grows
  # with projects or pins (page_query_budget_test.rb). Memoised: the sidebar and tab bar both read.
  SIDEBAR_PROJECTS = 8

  def sidebar_projects
    @sidebar_projects ||= current_user.projects.where.not(status: "archived")
                                      .order(updated_at: :desc).limit(SIDEBAR_PROJECTS).to_a
  end

  # [pin, folder name] for each pin whose folder is live, in pinned order. A tombstoned folder's pin
  # is skipped here but kept in the table, so restoring the folder restores the pin.
  def sidebar_pins
    @sidebar_pins ||= begin
      pins = current_user.pins.ordered.to_a
      names = current_user.nodes.present.where(node_id: pins.map(&:node_id), kind: "dir")
                          .pluck(:node_id, :name).to_h
      pins.filter_map { |pin| [ pin, names[pin.node_id] ] if names.key?(pin.node_id) }
    end
  end

  # Inventory earns its sidebar entry once it is used, or while the maker is standing in it, so the
  # current page always has a lit link. Memoised: the rail and the More sheet both ask.
  def sidebar_inventory?
    return @sidebar_inventory if defined?(@sidebar_inventory)

    @sidebar_inventory = rail_section == "inventory" || current_user.inventory_items.exists?
  end

  # The one answer to "which link is lit", so exactly one is. A key, compared by sidebar_aria:
  #   [:home] [:library] [:pin, node_id] [:project, id] [:all_projects] [:models] [:inventory]
  #   [:tools] [:tool, key] [:trash] [:settings] [:help] [:place, key]
  # The 3D models view and the places light their own links though their section is files. On the
  # Files page and a file's page the deepest pinned folder on the breadcrumb (`@crumbs`) wins over
  # Library. On a project page the project's link wins unless it is older than the eight listed;
  # then All projects, never nothing.
  def sidebar_current
    @sidebar_current ||=
      case rail_section
      when "home" then [ :home ]
      when "files"
        if controller_path == "files/models"
          [ :models ]
        elsif controller_path == "files/places"
          # The route resolved the place, so the key is real or the page 404'd.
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
        # A pinned tool's own page lights its pinned link. The calculator never lights: it is a
        # modal, not a page.
        key = params[:key].to_s if controller_path == "tools/addons"
        key = ToolPins::MATERIAL if %w[tools/materials tools/material_measurements].include?(controller_path)
        key && key != ToolPins::CALCULATOR && current_user.tool_pins.pinned?(key) ? [ :tool, key ] : [ :tools ]
      when "trash" then [ :trash ]
      when "settings" then [ :settings ]
      when "help" then [ :help ]
      end
  end

  def sidebar_aria(key) = sidebar_current == key ? "page" : nil

  # The right-click menu on a tool (toolmenu_controller.js). The server writes the URL and the
  # state, so the menu says what a click does and never assembles a path. `extra` is merged in for
  # callers with their own data (the calculator's opener).
  def tool_menu_data(key, label, extra = {})
    pinned = current_user.tool_pins.pinned?(key)
    { action: "contextmenu->toolmenu#open", tool_pin_url: tools_pin_path(key), tool_pinned: pinned.to_s,
      tool_name: label }.merge(extra)
  end

  # In the icon rail a pinned tool's link hides with its label, since they all wear the Tools glyph,
  # so Tools carries the lit mark there instead. A class, never aria-current, so the markup still
  # lights exactly one link; shell.css draws it only in the icon rail. Projects and pinned folders
  # do not need this: their monogram tiles stay visible.
  def sidebar_family_lit?(family) = { tool: :tools }[sidebar_current&.first] == family

  # A project's or pinned folder's face in the icon rail: the first letter or digit of its name in a
  # tile. aria-hidden, because the link's `title` is its accessible name there. A name with no letter
  # or digit falls back to a middle dot, never a symbol (no emoji, design-system.md rule 13).
  #
  # The letter is drawn from an attribute (`content: attr(data-monogram)`), never a text node: the
  # link's text must stay exactly the name, which every lit-link assertion reads.
  def rail_monogram(name)
    tag.span(class: "rail-monogram", "aria-hidden": "true",
             data: { monogram: name.to_s[/[[:alnum:]]/]&.upcase || "·" })
  end

  # The phone tab bar: four destinations, each lit by the sidebar's answer. More is `tabbar_more_links`.
  def tabbar_links
    current = sidebar_current&.first
    [
      [ "Recent", root_path, :recent, current == :home ],
      # The 3D models view and the places are Library views; the bar has no tab of its own for them.
      [ "Library", files_path, :files, %i[library pin models place].include?(current) ],
      [ "Projects", projects_path, :projects, %i[project all_projects].include?(current) ],
      [ "Tools", tools_path, :tools, %i[tools tool].include?(current) ]
    ]
  end

  # The tab bar's fifth tab. Below 720px the rail is gone, so every rail destination the four tabs
  # lack lives behind More, or a phone could not reach Settings, Trash, Help or Sign out. Lit by
  # `sidebar_current` like everything else; the More tab itself lights through CSS (`:has()`), never
  # a second decision here. The Account page lights Settings, so its own item never lights.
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

  # The theme button names what a click does, not what is on. Keyed by the current theme, as the
  # rail cycles light -> dark -> system. theme_controller.js reads this map from the button's
  # `data-theme-actions-value`, so the words live here once.
  THEME_ACTIONS = { "light" => "Switch to dark", "dark" => "Use system theme", "system" => "Switch to light" }.freeze

  def theme_action_label = THEME_ACTIONS.fetch(ui_theme)

  # The search shortcut's hint per platform: ⌘K on Apple devices, Ctrl+K elsewhere.
  # rail_controller.js listens for both, so a misread user agent costs a label, never the shortcut.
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

  # The folder glyph on tiles, rows, the trash and the folder field: the rail's own `files` path, so
  # a folder looks the same everywhere (no emoji in the interface).
  def folder_glyph
    tag.svg(viewBox: "0 0 16 16", class: "folder-glyph", "aria-hidden": "true") do
      tag.path(d: ICON_PATHS.fetch(:files), fill: "none", stroke: "currentColor",
               "stroke-width": "1.5", "stroke-linejoin": "round", "stroke-linecap": "round")
    end
  end

  # Whose a kept tool is (lib/kept_tools.js). A kept tool outlives a sign-out in its tab, so each
  # records this marker and a page with a different one ends it instead of showing it. Compared for
  # equality only. A digest so the markup carries no readable account number; it is not a secret.
  def kept_tool_owner = Digest::SHA256.hexdigest("kept-tools:#{current_user.id}")[0, 16]

  # Where the top bar's Back points when the tab has nothing of ours behind this page (a click
  # normally steps back in history, back_controller.js): the referer when it is ours
  # (#back_target_path's origin check is what lets a client header reach an href), else the
  # breadcrumb's parent, else Recent.
  #
  # nil when that answer is this page, so the layout draws the control disabled.
  def topbar_back_path
    target = back_target_path(default: breadcrumb_parent_path || root_path)
    target unless target == request.fullpath
  end

  # The last link of the page's breadcrumb, its parent place, read from the rendered crumbs so no
  # page says it twice. A root-relative path or nothing, for #safe_referer_path's reason.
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

  # The browser chrome's colour: the dark ground for dark, the light one for light and for system,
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
