# What Save writes: #column (the six maps the layout reads back), #blocks_from (a row's worth of
# attributes per block) and #page_from (the description and the cover node id).
#
# Nested inside `class Project::LayoutDocument`, not `module Project::LayoutDocument::…`: the
# methods read the document's constants by bare name, and constant lookup is lexical.
class Project::LayoutDocument
  module Save
    # --- the column -------------------------------------------------------------------------------

    def column(draft)
      panels = draft["panels"]
      # A block's own content is not a panel override: a link's `title` is its label and belongs in
      # its row, so the sparse text maps skip blocks. `order`, `hidden` and `widths` do carry block
      # keys, since those are the arrangement.
      arranged = panels.reject { |e| e["kind"] }
      # A tab is in `order` and `titles` (its name) and nowhere else.
      tabs = panels.select { |e| e["kind"] == "tab" }
      sized = panels.reject { |e| e["kind"] == "tab" }
      { "order" => panels.map { |e| e["key"] },
        "hidden" => sized.select { |e| e["hidden"] }.map { |e| e["key"] },
        "views" => arranged.filter_map { |e| [ e["key"], e["view"] ] if e["view"] }.to_h,
        # Widths are written for every panel, defaults included, on purpose: a Save records the
        # arrangement the maker saw, and a folder added later still falls through to default_width.
        # Titles stay sparse for the opposite reason: a maker never chose a default label, so a
        # PANEL_LABELS change must still reach a saved project. Do not unify the two.
        "widths" => sized.to_h { |e| [ e["key"], e["width"] ] },
        "titles" => arranged.filter_map { |e| [ e["key"], e["title"] ] if e["title"] }.to_h.merge(tabs.to_h { |e| [ e["key"], e["name"] ] }),
        "intros" => arranged.filter_map { |e| [ e["key"], e["intro"] ] if e["intro"] }.to_h }
    end

    # --- what Save writes beside the column -------------------------------------------------------

    # One hash per block in the draft's order, keyed as the draft keys it; Save mints the real key
    # for a `new-` one. Every field is present, nil included, so a cleared attribute is written as
    # a clear rather than left behind.
    def blocks_from(draft)
      draft["panels"].select { |e| ProjectBlock::KINDS.include?(e["kind"]) }.map do |e|
        { "key" => e["key"], "kind" => e["kind"],
          # A link's `title` is the row's `heading`: one column, so a kind change keeps its label.
          "heading" => e["kind"] == "link" ? e["title"] : e["heading"],
          "body" => e["body"], "url" => e["url"], "line" => e["line"], "caption" => e["caption"], "node_id" => e["file"] }
      end
    end

    # nil means "this document says nothing about the page", not a blank description: Save must
    # then leave the project's description alone rather than clearing it.
    def page_from(draft)
      return nil unless draft["page"].is_a?(Hash)

      { "description" => draft["page"]["description"].presence, "cover_node_id" => draft["page"]["cover"].presence }
    end
  end
end
