# The YAML a maker copies out of the editor: a draft as text, folders by name and the cover by
# path, never node ids, and anything it cannot name said in the header.
#
# Nested inside `class Project::LayoutDocument`, not `module Project::LayoutDocument::…`: the
# methods read the document's constants by bare name, and constant lookup is lexical.
class Project::LayoutDocument
  module Export
    # --- export ------------------------------------------------------------------------------

    def to_yaml(draft = self.draft, project_name:)
      panels = draft["panels"].filter_map do |e|
        out = {}
        # A tab is two lines: `next out` leaves before the width/view/hidden tail, which a tab lacks.
        if e["kind"] == "tab"
          out["tab"] = e["name"]
          out["id"] = e["key"].delete_prefix(Project::PanelLayout::TAB_PREFIX) unless new_key?(e["key"])
          next out
        end
        if @layout.folder?(e["key"])
          # Total: a folder gone between the two reads has no name, and is left out of the text
          # rather than raising on every editor render.
          name = @names[@layout.folder_id(e["key"])]
          next unless name

          out["folder"] = name
        else
          out["panel"] = e["key"]
        end
        out["title"] = e["title"] if e["title"]
        out["intro"] = e["intro"] if e["intro"]
        out["width"] = e["width"]
        out["view"] = e["view"] if e["view"]
        out["hidden"] = true if e["hidden"]
        out
      end
      page = {}
      cover = draft.dig("page", "cover")
      cover_path = cover && @images[cover.to_s]
      page["cover"] = cover_path if cover_path
      doc = { "layout" => VERSION }
      doc["page"] = page if page.any?
      doc["panels"] = panels
      body = Psych.dump(doc, line_width: -1).delete_prefix("---\n")
      header = "# #{project_name.to_s.gsub(/\s+/, ' ').strip}, page layout. Paste into another project's editor to reuse it.\n"
      # A cover outside the project folder has no path to write, so the header says so rather than
      # dropping it silently.
      header += "#{COVER_OUTSIDE_NOTE}\n" if cover && !cover_path
      header + body
    end
  end
end
