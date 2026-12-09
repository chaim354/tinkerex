# WHAT SAVE WRITES: #column (the six maps the layout reads back), #blocks_from (a row's worth of
# attributes per block) and #page_from (the description and the cover node id). Moved out of
# app/models/project/layout_document.rb verbatim.
#
# NESTED INSIDE `class Project::LayoutDocument`, NOT `module Project::LayoutDocument::…`: the
# methods below read the document's constants (VERSION, RETIRED_PANELS, Result, …) by their bare
# names, and constant lookup is lexical, so the class has to be in the lexical scope.
class Project::LayoutDocument
  module Save
    # --- the column -------------------------------------------------------------------------------

    def column(draft)
      panels = draft["panels"]
      # A BLOCK'S OWN CONTENT IS NOT A PANEL OVERRIDE (2026-09-09, content blocks): a link entry
      # carries `title`, which is the LINK'S LABEL and belongs in its row, so the three sparse text
      # maps are built from the entries that are not blocks. `order`, `hidden` and `widths` DO carry
      # block keys — those are the arrangement, which is exactly what this column holds.
      arranged = panels.reject { |e| e["kind"] }
      # A TAB IS IN `order` AND `titles` AND NOWHERE ELSE (2026-09-09, tabs; spec §3): its name is a
      # title, its key has no width, no view, no intro and no hidden flag.
      tabs = panels.select { |e| e["kind"] == "tab" }
      sized = panels.reject { |e| e["kind"] == "tab" }
      { "order" => panels.map { |e| e["key"] },
        "hidden" => sized.select { |e| e["hidden"] }.map { |e| e["key"] },
        "views" => arranged.filter_map { |e| [ e["key"], e["view"] ] if e["view"] }.to_h,
        # WIDTHS ARE WRITTEN FOR EVERY PANEL, DEFAULTS INCLUDED, BY DESIGN: a Save records the
        # arrangement the maker saw and approved, and the width is a control they operated. A folder
        # added later still falls through to default_width (Layout#width_for is `||`), so this is
        # additive, not the freezing bug the retired chooser's move branch had. Titles stay sparse
        # for the opposite reason: a maker never chose a default label, so a PANEL_LABELS change
        # must still reach a saved project. Do not "tidy" this into a filter on non-defaults.
        "widths" => sized.to_h { |e| [ e["key"], e["width"] ] },
        "titles" => arranged.filter_map { |e| [ e["key"], e["title"] ] if e["title"] }.to_h.merge(tabs.to_h { |e| [ e["key"], e["name"] ] }),
        "intros" => arranged.filter_map { |e| [ e["key"], e["intro"] ] if e["intro"] }.to_h }
    end

    # --- what Save writes beside the column -------------------------------------------------------

    # One hash per block IN THE DRAFT'S ORDER, keyed as the draft keys it (`block:<key>` or
    # `block:new-<n>`) — Save mints the real key for a `new-` one. EVERY FIELD IS PRESENT, nil
    # included, so an attribute cleared in the editor is written as a clear rather than left behind.
    def blocks_from(draft)
      draft["panels"].select { |e| ProjectBlock::KINDS.include?(e["kind"]) }.map do |e|
        { "key" => e["key"], "kind" => e["kind"],
          # A LINK'S `title` IS THE ROW'S `heading`: one column, so a kind change keeps its label.
          "heading" => e["kind"] == "link" ? e["title"] : e["heading"],
          "body" => e["body"], "url" => e["url"], "line" => e["line"], "caption" => e["caption"], "node_id" => e["file"] }
      end
    end

    # nil MEANS "THIS DOCUMENT SAYS NOTHING ABOUT THE PAGE", which is not the same as a page with a
    # blank description: a draft posted by an older browser has no `page`, and Save must leave the
    # project's own description alone rather than clearing it.
    def page_from(draft)
      return nil unless draft["page"].is_a?(Hash)

      { "description" => draft["page"]["description"].presence, "cover_node_id" => draft["page"]["cover"].presence }
    end
  end
end
