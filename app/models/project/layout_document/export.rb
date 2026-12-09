# The YAML a maker copies out of the editor: a draft as text, folders and files by name and path,
# never node ids, and anything it cannot name said in the header.
#
# Nested inside `class Project::LayoutDocument`, not `module Project::LayoutDocument::…`: the
# methods read the document's constants by bare name, and constant lookup is lexical.
class Project::LayoutDocument
  module Export
    # --- export ------------------------------------------------------------------------------

    def to_yaml(draft = self.draft, project_name:)
      dropped = []
      dropped_files = []
      panels = draft["panels"].filter_map do |e|
        out = {}
        # A tab is two lines: `next out` leaves before the width/view/hidden tail, which a tab lacks.
        if e["kind"] == "tab"
          out["tab"] = e["name"]
          out["id"] = e["key"].delete_prefix(Project::Kind::TAB_PREFIX) unless new_key?(e["key"])
          next out
        end
        if e["kind"]
          out["block"] = e["kind"]
          # A `new-` key carries no `id:`: it names nothing outside this browser session, and a
          # pasted `id: new-1` would read as an unknown id and create a second block.
          out["id"] = e["key"].delete_prefix(Project::Kind::BLOCK_PREFIX) unless new_key?(e["key"])
          case e["kind"]
          when "text"
            out["heading"] = e["heading"] if e["heading"]
            out["body"] = e["body"] if e["body"]
          when "link"
            # Guarded like the other arms: a row gone between two reads leaves no url, and a bare
            # `url:` null re-applies as an error.
            out["url"] = e["url"] if e["url"]
            out["title"] = e["title"] if e["title"]
            out["line"] = e["line"] if e["line"]
          when "image"
            # Total like the folder branch: an image outside the project folder has no shareable
            # name, so it is left out rather than exported as a node id, and said in the header,
            # because a silent drop re-applied to this page would move the block to the end.
            path = @images[e["file"].to_s]
            unless path
              dropped << e["key"]
              next
            end

            out["file"] = path
            out["caption"] = e["caption"] if e["caption"]
          when "file"
            # The image arm's rule, against every file in the folder: no shareable path, no entry,
            # and the header says so.
            path = @files[e["file"].to_s]
            unless path
              dropped_files << e["key"]
              next
            end

            out["file"] = path
            out["heading"] = e["heading"] if e["heading"]
          end
        elsif @layout.folder?(e["key"])
          # Total: a folder gone between the two reads has no name, and is left out of the text
          # rather than raising on every editor render.
          name = @names[@layout.folder_id(e["key"])]
          next unless name

          out["folder"] = name
        else
          out["panel"] = e["key"]
        end
        unless e["kind"]
          out["title"] = e["title"] if e["title"]
          out["intro"] = e["intro"] if e["intro"]
        end
        out["width"] = e["width"]
        out["view"] = e["view"] if e["view"]
        out["hidden"] = true if e["hidden"]
        out
      end
      page = {}
      page["description"] = draft.dig("page", "description") if draft.dig("page", "description").present?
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
      dropped.each do |key|
        header += format(IMAGE_OUTSIDE_NOTE, new_key?(key) ? "new" : key.delete_prefix(Project::Kind::BLOCK_PREFIX)) + "\n"
      end
      dropped_files.each do |key|
        header += format(FILE_OUTSIDE_NOTE, new_key?(key) ? "new" : key.delete_prefix(Project::Kind::BLOCK_PREFIX)) + "\n"
      end
      header + body
    end
  end
end
