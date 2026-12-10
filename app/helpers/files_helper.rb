module FilesHelper
  # A sortable column header. Clicking the active column flips its direction; any other starts
  # ascending. `extra` carries the folder and filter params so sorting never drops them
  # (FilesController#files_query_base decides that set).
  #
  # Every header carries aria-sort, inactive ones "none" included: a "▲" is invisible to a screen
  # reader, and a table where only one `th` has the attribute reads as having no other sortable columns.
  def sort_header(label, key, current_sort, current_dir, extra = {}, col: nil)
    active = current_sort == key
    next_dir = (active && current_dir == "asc") ? "desc" : "asc"
    arrow = active ? (current_dir == "asc" ? " ▲" : " ▼") : ""
    aria  = active ? (current_dir == "asc" ? "ascending" : "descending") : "none"
    tag.th("aria-sort": aria, class: [ ("sorted" if active), col ].compact.join(" ").presence) do
      link_to("#{label}#{arrow}", files_path(extra.merge(sort: key, dir: next_dir)))
    end
  end

  # The right-click menu's wire contract, built once. filemenu_controller.js never assembles a URL;
  # it reads these attributes and nothing else, so this hash is the menu, and a surface that spells
  # it out itself can lose an entry silently (file_menu_wiring_test.rb). An attribute nothing writes
  # is an entry nothing renders.
  #
  # `origin` is an argument, not `@addon_origins`, so surfaces without that ivar can use this. A nil
  # origin must yield nil, not "": `data-x=""` still renders the attribute, and the tests match on
  # attribute presence.
  #
  # Not a shared `_file_cell` partial: the `link_to` bodies differ; only this data is identical.
  # `node_name` is read off the caller's node, never looked up, which would be a query per row.
  #
  # Details is the Library with this file selected, in its own folder; a root file's nil parent is
  # dropped by `files_path`. `delete_confirm` comes from #delete_confirm, so every Delete door asks
  # the same sentence.
  def file_menu_data(node, origin)
    { action: "contextmenu->filemenu#open",
      node_name: node.name,
      note_url: file_notes_path(node.node_id),
      download_url: blob_file_path(node.node_id, download: 1),
      delete_url: file_path(node.node_id),
      delete_confirm: delete_confirm(node.name, kind: "file"),
      details_url: files_path(folder: node.parent_node_id, selected: node.node_id),
      addon_open_url: origin&.dig(:url),
      addon_open_label: origin&.dig(:label) }
  end

  # A folder's menu is Delete alone, a separate builder because the two payloads share one key, and
  # what a folder has is decided here, where the node is visible, not by a controller passing nils.
  #
  # No `node_id` key, deliberately: `data-node-id` is the thumbnail poll's key, and a folder has
  # nothing to poll for. Unconditional because a directory delete cascades on every backend (§14a).
  def folder_menu_data(node_id, node_name)
    { action: "contextmenu->filemenu#open", node_name:, delete_url: file_path(node_id),
      delete_confirm: delete_confirm(node_name, kind: "dir") }
  end

  # What every Delete asks, one sentence per kind. A folder says it takes its contents because it
  # does (§14a); a file goes to Trash, so its question is the plain one. Every Delete control, the
  # menu included, asks through here.
  def delete_confirm(name, kind:)
    kind.to_s == "dir" ? "Delete the folder #{name} and everything in it?" : "Delete #{name}?"
  end

  # The row and card actions' icons. Below 480px a list row draws these instead of words so its
  # controls fit one line; a grid card always does. The words stay in the markup as labels and the
  # accessible name says what each acts on, so an icon never names a control alone. `delete` is the
  # rail's trash glyph, read rather than copied.
  ACTION_ICON_PATHS = {
    details: "M8 2a6 6 0 1 0 0 12A6 6 0 0 0 8 2z M8 7.25v3.5 M8 5v.01",
    download: "M8 2.5v7.5 M4.75 7L8 10.25 11.25 7 M3 13h10",
    delete: ShellHelper::ICON_PATHS.fetch(:trash)
  }.freeze

  # A version stack's count chip: "4 versions" counts every member, but a stack whose other members
  # are all backups or copies says "1 backup", because a backup is not a version a maker chose.
  def stack_count_label(stack)
    others = stack.members.drop(1)
    others.all?(&:copy?) ? pluralize(others.size, "backup") : "#{stack.size} versions"
  end

  # A DOM id for one stack, hashed from its latest member's node id: node ids are not guaranteed to
  # be valid ids, and a page shows a stack once.
  def stack_dom_id(stack) = "stack-#{Digest::SHA256.hexdigest(stack.latest.node_id.to_s).first(12)}"

  def action_icon(name)
    tag.svg(viewBox: "0 0 16 16", class: "action-icon", "aria-hidden": "true") do
      tag.path(d: ACTION_ICON_PATHS.fetch(name), fill: "none", stroke: "currentColor",
               "stroke-width": "1.5", "stroke-linejoin": "round", "stroke-linecap": "round")
    end
  end

  # Where each result row sits, for shared/_result_group: `{ record_id => [folder_id, path] }` from
  # the caller's `{ record_id => folder_id }`. A nil folder id is the root and its path is "". A row
  # with no entry, or with a broken chain (`path_for` nil), names nothing rather than claim the root.
  # `tree` is the caller's, one per request.
  def result_folders(folder_ids, tree:)
    folder_ids.each_with_object({}) do |(record_id, folder_id), out|
      path = tree.path_for(folder_id)
      out[record_id] = [ folder_id, path ] unless path.nil?
    end
  end

  # One action's inside: its icon, then its word. `.row-action-label` is what a narrow row and a
  # grid card hide (components.css), never the control's accessible name, which the caller sets.
  def row_action_content(icon, label)
    safe_join([ action_icon(icon), tag.span(label, class: "row-action-label") ])
  end

  # The poll cell's half: what thumbs_controller.js reads (`dataset.nodeId`; a cell without one sends
  # `ids=undefined`). Separate from the menu because they are not co-extensive: a folder gets a menu
  # and no cell, and some surfaces get the cell and no menu.
  #
  # `ext_label` is an argument and must not be derived from the name: some callers pass "" or "IMG",
  # which are no file's extension, and deriving it would copy the extension vocabulary (§14d).
  def thumb_cell_data(node_id, ext_label)
    { thumbs_target: "cell", node_id:, ext: ext_label }
  end

  # A file tile is a selection item for Details: the file menu's Details dispatches
  # `filemenu:details`, answered by selection_controller.js#details. The action is appended, never
  # replaced. A folder is never passed through this: a folder click navigates into it.
  def with_selection(data, node_id)
    data.merge(selection_target: "item", selection_id: node_id,
               action: [ data[:action], "filemenu:details->selection#details" ].compact.join(" "))
  end

  # A file link that opens on a click and in a new tab on a double-click (fileopen_controller.js).
  # The action is appended, never replaced, because the menu and the poll share the hash. `new_tab:`
  # is only for a link whose href is not the file page, and is otherwise absent rather than nil.
  def file_open_data(data = {}, new_tab: nil)
    opened = data.merge(action: [ data[:action], "click->fileopen#click" ].compact.join(" "))
    new_tab ? opened.merge(fileopen_new_tab_url: new_tab) : opened
  end

  # What the Type column shows, which must agree with what the Type header sorts by
  # (Library::Listing::InFolder#sort_key): the extension, "Folder" for a directory, "Symlink" for a
  # symlink (a first-class Node kind git-on-mount depends on, which sort_key groups as "symlink"
  # too). An extension-less file gets the table's em-dash.
  #
  # It reads `kind` and `name` and nothing else, so a Node, a FileLayer::FileInfo and a
  # FileLayer::TrashEntry all take it as they are: one label for one question on every surface.
  def file_type_label(node)
    return "Folder" if node.kind == "dir"
    return "Symlink" if node.kind == "symlink"

    File.extname(node.name).delete(".").upcase.presence || "—"
  end

  # Derived, never hand-written: FileAttachment's ROLE_BY_EXT for the grouping, ROLE_LABELS for the
  # labels and order, so this and the project Files panel's headings cannot drift
  # (test/helpers/files_helper_test.rb). `other` drops out because no extension maps to it.
  EXT_FAMILIES = FileAttachment::ROLE_LABELS.filter_map { |role, label|
    exts = FileAttachment::ROLE_BY_EXT.select { |_ext, r| r == role }.keys.freeze
    [ label, exts ] if exts.any?
  }.to_h.freeze

  # The type dropdown's `<optgroup>`s: [[family label, [[ext, count], ...]], ...].
  #
  # `facets` is what the library holds (Library::Listing#ext_facets); EXT_FAMILIES decides only
  # grouping and order, never membership, so nobody is offered a type they have never owned.
  # Anything the vocabulary does not know lands in "Other" rather than being dropped.
  #
  # Active extensions are excluded: the dropdown adds and the chips remove, and re-adding an active
  # type would be a control that changes nothing.
  def ext_facet_groups(facets, active_exts)
    remaining = facets.except(*active_exts)
    known = EXT_FAMILIES.filter_map do |label, exts|
      entries = exts.select { |e| remaining.key?(e) }.sort.map { |e| [ e, remaining[e] ] }
      [ label, entries ] if entries.any?
    end
    other = (remaining.keys - EXT_FAMILIES.values.flatten).sort.map { |e| [ e, remaining[e] ] }
    other.any? ? known + [ [ "Other", other ] ] : known
  end

  # The URL for toggling `ext` into or out of the active set.
  #
  # `folder` does not ride along, because activating a filter leaves the folder; nor do `sort`/`dir`,
  # which are cookie-persisted and would freeze into a bookmarked chip URL. `q` must ride along: a
  # search and a type filter compose into one question, and dropping it would silently answer a
  # different one.
  def ext_toggle_path(ext, active_exts, q: nil)
    toggled = active_exts.include?(ext) ? active_exts - [ ext ] : active_exts + [ ext ]
    files_path({ ext: toggled.presence&.join(","), q: }.compact)
  end

  # Can another extension still be turned on? `resolve_exts` keeps only the first MAX_EXTS, so past
  # that an inactive chip would link to a value the controller silently drops. Both the chips and
  # the free-text field ask this one predicate.
  def ext_slots_left?(active_exts) = active_exts.size < FilesController::MAX_EXTS

  # The one sentence both full-set controls say, defined once so the two cannot drift.
  def ext_limit_title
    "Turn one off first — at most #{FilesController::MAX_EXTS} types at a time."
  end

  # A KiCad schematic or board. Reads FilesController::KICANVAS_EXTS rather than a second copy, so
  # the Schematics section and the :kicanvas preview can never name different formats.
  def kicad?(name)
    FilesController::KICANVAS_EXTS.include?(File.extname(name).downcase.delete("."))
  end

  # The one wire shape gerber_controller.js reads for a zipped export: the zip's name and URL,
  # `archive: true`, and the member paths the browser extracts with JSZip. Built here so no second
  # spelling of these keys exists. Its loose-layer sibling is FilePreview#gerber_layer_for.
  def gerber_archive_entry(name:, url:, members:)
    { name:, url:, archive: true, members: }
  end

  # One number formatter for both recipe panels (laser and CNC). Round, never truncate: `.to_i` shows
  # 6.67 mm/s as "6", a wrong setting displayed as the real one. Then drop a trailing zero, so 50.0
  # reads "50". Three decimals because MageMetadata#num rounds tool values to three, so the panel
  # and the stored hash agree.
  #
  # Numeric strings are accepted (the hash comes out of a JSON column); anything that is not a
  # number is nil, so a metadata gap renders as an empty cell, not "nil" beside a unit.
  RECIPE_DECIMALS = 3

  def recipe_num(value)
    return nil if value.nil?

    f = Float(value, exception: false)
    return nil if f.nil?

    r = f.round(RECIPE_DECIMALS)
    (r == r.to_i ? r.to_i : r).to_s
  end

  # A drawing's size in both units, "120.5 × 80 mm · 4.74 × 3.15 in". Inches always at two places,
  # finer than the 0.1 mm a LightBurn size is stored at. nil for anything that is not two numbers.
  def dimensions_text(width, height)
    w = Float(width, exception: false)
    h = Float(height, exception: false)
    return nil if w.nil? || h.nil?

    inches = [ w, h ].map { |mm| format("%.2f", mm / Previews::Dimensions::MM_PER_INCH) }
    "#{recipe_num(w)} × #{recipe_num(h)} mm · #{inches.join(' × ')} in"
  end

  # The size facts from the thumbnail row, or nil. Showable rows only: a pending row repointed at new
  # content still holds the previous content's size until its render lands. A rebuilding row is
  # this same content, so its size is right.
  def file_dimensions(thumbnail)
    return nil unless thumbnail&.showable?

    Previews::Dimensions.from_metadata(thumbnail.metadata)
  end
end
