# The project page's panel headings and helpers, written once for the maker's page and the
# visitor's. The layout is an argument: the maker's page holds @panel_layout, the public page
# `pub.layout`, and the shared projects/_wiring partial is handed whichever it renders for.
module ProjectsHelper
  # What the editor calls one block. A block has no PANEL_LABELS entry and no folder name to fall
  # back on, and the heading is what tells two text blocks apart in an aria label. A helper because
  # both ProjectsController#show and projects/_block_templates need it.
  BLOCK_LABELS = { "text" => "Text block", "link" => "Link", "image" => "Image", "file" => "File" }.freeze

  # A File block's sandbox frame on the maker's own page: the sandbox URL under a fresh owner token
  # for an HTML file, nil for any other (which frames Files::EmbedsController#show instead).
  def file_block_frame_url(node)
    return nil unless FileAttachment.html?(node.name)

    sandbox_path(HtmlSandbox.token_for(owner: current_user, node:), node.name)
  end

  def block_label(block)
    name = BLOCK_LABELS.fetch(block.kind, "Block")
    block.heading.present? ? "#{name}: #{block.heading}" : name
  end

  # Where "+ Add panel" lands: each on-demand panel's element id, so the link opens the panel and
  # scrolls to it. `project-tasks` is also Projects::TasksController's turbo-stream target and must
  # not be renamed. Keyed exactly as ProjectsController::ON_DEMAND, which `fetch` holds it to.
  PANEL_ANCHORS = { "build_log" => "project-build-log", "tasks" => "project-tasks", "bom" => "project-bom",
                    "wiring" => "project-wiring", "releases" => "project-releases",
                    "sheets" => "project-sheets", "calculations" => "project-calculations" }.freeze

  # Sort by status is the lifecycle, not the alphabet: the SQL sort is alphabetical, so the page's
  # array is re-ordered here by Project::STATUSES, with the SQL sort's name and id tiebreak. Every
  # other sort passes through.
  def projects_in_order(projects, sort)
    return projects unless sort == "status"

    projects.sort_by { |p| [ Project::STATUSES.index(p.status) || Project::STATUSES.size, p.name.to_s, p.id ] }
  end

  # Is this panel on the page being rendered: visible in the layout and not an absent on-demand
  # panel. The stats line counts a panel's rows only when this is true, so it never counts what the
  # maker cannot see. `absent` is nil in the editor, where every visible panel draws.
  def panel_on_page?(layout, key, absent)
    layout.visible?(key) && !Array(absent).include?(key)
  end

  # The panels the project's type hides that still hold rows (Project::HiddenRows), once per render,
  # for the hub's "Also in this project" line. A controller that sets @hidden_rows itself is used
  # as-is; the sheets come from the page's own load, so they cost no query.
  def project_hidden_rows
    @hidden_rows ||= @project.hidden_rows(layout: @panel_layout, sheets: @sheets)
  end

  # What "Also in this project" calls one hidden panel: its rows in the maker's words, and the BOM
  # under its own heading, because "3 lines" alone names nothing.
  HIDDEN_ROW_NOUNS = { "build_log" => "build log entry", "tasks" => "task", "wiring" => "connection",
                       "releases" => "release", "sheets" => "sheet", "calculations" => "saved calculation" }.freeze

  def hidden_row_label(entry, layout)
    if entry.key == "bom"
      "#{panel_title(layout, 'bom')} (#{pluralize(entry.count, 'line')})"
    else
      pluralize(entry.count, HIDDEN_ROW_NOUNS.fetch(entry.key))
    end
  end

  # Where one opens: the panel's own page where it has one (the BOM, the one sheet), else the layout
  # editor at that panel, whose strip holds its Show control.
  def hidden_row_path(project, entry)
    return project_bom_path(project) if entry.key == "bom"
    return sheet_path(entry.sheet_id) if entry.sheet_id

    edit_layout_project_path(project, anchor: PANEL_ANCHORS.fetch(entry.key))
  end

  # The maker's title, else the default label: Project::PANEL_LABELS for a fixed key, the folder's
  # own name (which only the caller knows) for a folder key.
  def panel_title(layout, key, default = nil)
    layout.title_for(key, default || Project::PANEL_LABELS.fetch(key.to_s))
  end

  # The shelf-group headings. Yields each key for its slot markup and draws a heading before every
  # run of consecutive rendered panels whose folder's shelf is in the same group. A panel that
  # renders nothing neither draws nor breaks a run, which is why this is decided after the body is
  # known. Each key is yielded once, and a call is one grid: a run never continues across calls.
  def panels_with_group_heads(keys, layout)
    previous = nil
    parts = keys.filter_map do |key|
      body = yield(key)
      next if body.blank?

      group = layout.shelf_group_for(key)
      head = tag.h2(group, class: "group-head shelf-group-head") if group && group != previous
      previous = group
      safe_join([ head, body ].compact)
    end
    safe_join(parts)
  end

  # A text block's Markdown on the maker's page: relative links resolve against the project folder,
  # a link opens the file's page and a picture loads its bytes, through the same
  # Readme.render_markdown the README panel uses, so the two cannot disagree.
  def project_markdown(text, listing)
    Readme.render_markdown(text.to_s, base_path: listing.path, index: listing.path_index,
                                  link: RepoCard::DEFAULT_LINK, image_link: maker_image_link(listing, @page_thumbs))
  end

  # The maker's picture of a file, by node: an image file is its bytes (the blob route); any other
  # file is its showable thumbnail. nil drops the <img>, which is why Live::ImageLine writes a link
  # while no thumbnail is ready. `thumbs` is the page's one ThumbnailMap; with none, every non-image
  # picture is dropped rather than broken.
  #
  # Which files are pictures is `Readme::Live.picture?`'s one answer, SVG included
  # (project_hub_audit_test.rb); keyed on `inline_image?` alone, an SVG with no thumbnail would vanish.
  def maker_image_link(listing, thumbs)
    lambda do |id|
      row = listing.row_for(id)
      next blob_file_path(id) if row.nil? || Readme::Live.picture?(row.node.name)

      thumb = thumbs&.thumb(id)
      thumb&.showable? ? preview_src(thumb) : nil
    end
  end

  # One muted line under the heading, or nothing. Escaped by `content_tag`; an intro is text.
  def panel_intro(layout, key)
    intro = layout.intro_for(key)
    content_tag(:p, intro, class: "panel-intro muted") if intro
  end

  # A link block's host, as written: where the link goes is the one thing a title cannot lie about.
  # `www.` is kept, so the card and the address bar agree.
  #
  # Total: a row written by a console or an older version must still render, so an unparseable URL
  # is an empty host, never a 500 (as layout_editor_controller.js's drawLinkCard does).
  def link_host(url)
    URI.parse(url.to_s).host.to_s
  rescue URI::Error
    ""
  end

  # A folder panel's Turbo Frame id. Not the layout key itself: the section inside keeps that id,
  # which anchors, tests and the editor name. ProjectsController matches frame requests against it.
  #
  # A plain CSS identifier, never the key's own spelling: `folder:<id>` has a colon, and Turbo finds
  # a frame in its Back snapshot with an unescaped `querySelector("#" + id)`, where a colon is a
  # pseudo-class. The lookup throws and Back shows the wrong folder (project_panel_navigation_test.rb).
  def panel_frame_id(key) = "frame-#{key.to_s.gsub(/[^A-Za-z0-9_-]/, '-')}"

  # The `at` a link carries: every panel's open folder as this render has it, with one panel moved
  # to `node_id`, or back to its own folder, which is no entry. nil when nothing is open.
  def panel_at(panel_id, node_id)
    at = (@panel_at || {}).merge(panel_id => node_id)
    at.reject { |pid, id| id.nil? || id == pid }.presence
  end

  # The three ways a folder link is used: a click, a middle-click (`auxclick`, which fires no
  # `click`) and the right-click menu (`contextmenu`, before the browser reads the href). Each
  # rebuilds the href first, so a new tab or a copied link carries every panel's open folder too.
  FOLDER_LINK_ACTION = "click->panel-at#follow auxclick->panel-at#follow contextmenu->panel-at#follow".freeze

  # What a folder link in a panel carries: it opts into the panel's frame (`_top` for every other
  # link inside) and advances the URL, so Back steps out of the folder. It names its panel for
  # panel_at_controller.js, which takes every other panel's open folder from the page's URL at click
  # time, because this render's @panel_at is stale once another frame has moved.
  def panel_folder_link_data(key, panel_id)
    { turbo_frame: panel_frame_id(key), turbo_action: "advance", action: FOLDER_LINK_ACTION, panel_at_panel: panel_id }
  end

  # One version stack among a panel's figures: the stack and its members' rows, latest first.
  StackFigure = Data.define(:stack, :rows) do
    def latest = rows.first
  end

  # What a panel's group draws, in order: each Row that stands alone, and a StackFigure where a
  # stack's first member stood. `folder_id` lets the backups that stack with these rows join them
  # here rather than in the Files panel's Backups group. With stacks off, rows come back as they went
  # in; a stack missing a member's row is drawn as the rows it has.
  def stack_figures(rows, folder_id: nil)
    all = rows + Array(@stacked_backups&.fetch(folder_id, nil))
    return all if @stacks.nil? || @stacks.stacks.empty?

    by_id = all.index_by(&:node_id)
    @stacks.collapse(all.map(&:node_id)).flat_map do |figure|
      next [ by_id[figure] ] unless figure.is_a?(Node::VersionStacks::Stack)

      members = figure.node_ids.filter_map { |id| by_id[id] }
      members.size == figure.size ? [ StackFigure.new(stack: figure, rows: members) ] : members
    end
  end
end
