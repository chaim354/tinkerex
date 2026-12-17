# The project page's panel headings and helpers, written once for the maker's page and the
# visitor's. The layout is an argument: the maker's page holds @hub.panel_layout, the public page
# `pub.layout`, and the shared projects/_wiring partial is handed whichever it renders for.
module ProjectsHelper
  # Where "+ Add panel" lands: each on-demand panel's element id, so the link opens the panel and
  # scrolls to it. `project-tasks` is also Projects::TasksController's turbo-stream target and must
  # not be renamed. Keyed exactly as Project::Hub::ON_DEMAND, which `fetch` holds it to.
  PANEL_ANCHORS = { "build_log" => "project-build-log", "tasks" => "project-tasks", "bom" => "project-bom",
                    "wiring" => "project-wiring", "releases" => "project-releases",
                    "sheets" => "project-sheets", "calculations" => "project-calculations" }.freeze

  # Whether the README panel offers its editor: the folder is there, and the README (if there is
  # one) is under the web editor's size cap. True with no README at all ("Write a README"). The cap
  # is FilesController's constant, never a second copy; Projects::ReadmesController enforces it.
  def readme_editable?(hub)
    row = hub.readme_row
    hub.listing.available? && (row.nil? || row.node.size.to_i <= FilesController::EDITABLE_MAX_BYTES)
  end

  # The maker's title, else the default label (Project::PANEL_LABELS).
  def panel_title(layout, key, default = nil)
    layout.title_for(key, default || Project::PANEL_LABELS.fetch(key.to_s))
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

  # The line under a tile's name in a Files row (Project::FilesSection): the file's size, after the
  # folder it sits in when that is beneath the row's own ("tiles · 468 KB").
  def file_tile_sub(folder, row)
    size = number_to_human_size(row.node.size)
    section = row.section.to_s
    inner = folder.loose? || section == folder.name.to_s ? "" : section.delete_prefix("#{folder.name}/")
    inner.empty? ? size : "#{inner} · #{size}"
  end

  # One muted line under the heading, or nothing. Escaped by `content_tag`; an intro is text.
  def panel_intro(layout, key)
    intro = layout.intro_for(key)
    content_tag(:p, intro, class: "panel-intro muted") if intro
  end

  # One version stack among a Files row's figures: the stack and its members' rows, latest first.
  StackFigure = Data.define(:stack, :rows) do
    def latest = rows.first
  end

  # What a Files row draws, in order: each Row that stands alone, and a StackFigure where a stack's
  # first member stood. `dir_ids` are the row's folder and every dir beneath it, so the backups that
  # stack with these rows join them here rather than the Backups row. With stacks off, rows come
  # back as they went in; a stack missing a member's row is drawn as the rows it has.
  def stack_figures(rows, dir_ids: [])
    all = rows + dir_ids.flat_map { |id| Array(@hub.stacked_backups[id]) }
    return all if @hub.stacks.stacks.empty?

    by_id = all.index_by(&:node_id)
    @hub.stacks.collapse(all.map(&:node_id)).flat_map do |figure|
      next [ by_id[figure] ] unless figure.is_a?(Node::VersionStacks::Stack)

      members = figure.node_ids.filter_map { |id| by_id[id] }
      members.size == figure.size ? [ StackFigure.new(stack: figure, rows: members) ] : members
    end
  end
end
