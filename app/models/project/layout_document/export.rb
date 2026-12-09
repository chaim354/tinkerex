# THE YAML A MAKER COPIES OUT OF THE EDITOR — a draft as text, folders and files by NAME and PATH,
# never node ids, and anything it cannot name said in the header. Moved out of
# app/models/project/layout_document.rb verbatim.
#
# NESTED INSIDE `class Project::LayoutDocument`, NOT `module Project::LayoutDocument::…`: the
# methods below read the document's constants (VERSION, RETIRED_PANELS, Result, …) by their bare
# names, and constant lookup is lexical, so the class has to be in the lexical scope.
class Project::LayoutDocument
  module Export
    # --- export ------------------------------------------------------------------------------

    def to_yaml(draft = self.draft, project_name:)
      dropped = []
      dropped_files = []
      panels = draft["panels"].filter_map do |e|
        out = {}
        # A SEPARATOR IN PLACE, TWO LINES AND NO MORE (2026-09-09, tabs; spec §4): `next out` leaves
        # before the width/view/hidden tail below, which a tab has none of.
        if e["kind"] == "tab"
          out["tab"] = e["name"]
          out["id"] = e["key"].delete_prefix(Project::Kind::TAB_PREFIX) unless new_key?(e["key"])
          next out
        end
        if e["kind"]
          out["block"] = e["kind"]
          # A `new-` KEY CARRIES NO `id:`: it names nothing outside this browser session, and a
          # pasted `id: new-1` would read as an unknown id and create a second block.
          out["id"] = e["key"].delete_prefix(Project::Kind::BLOCK_PREFIX) unless new_key?(e["key"])
          case e["kind"]
          when "text"
            out["heading"] = e["heading"] if e["heading"]
            out["body"] = e["body"] if e["body"]
          when "link"
            # GUARDED LIKE THE OTHER TWO ARMS (found in review): a row gone between two reads leaves
            # a kind-less entry with no url, and a bare `url:` null re-applies as an error.
            out["url"] = e["url"] if e["url"]
            out["title"] = e["title"] if e["title"]
            out["line"] = e["line"] if e["line"]
          when "image"
            # TOTAL like the folder branch below: an image whose file has left the project folder
            # has no shareable name, so it is left out of the text rather than exported as a node
            # id another project could not resolve — and SAID in the header, like the cover, because
            # a silent drop re-applied to this same page moved the block to the end (found in review).
            path = @images[e["file"].to_s]
            unless path
              dropped << e["key"]
              next
            end

            out["file"] = path
            out["caption"] = e["caption"] if e["caption"]
          when "file"
            # THE IMAGE ARM'S RULE, AGAINST THE MAP OF EVERY FILE IN THE FOLDER: no shareable path,
            # no entry — and the header says so.
            path = @files[e["file"].to_s]
            unless path
              dropped_files << e["key"]
              next
            end

            out["file"] = path
            out["heading"] = e["heading"] if e["heading"]
          end
        elsif @layout.folder?(e["key"])
          # TOTAL, LIKE #label BELOW (found in review): a folder key with no name — the layout and
          # the names built from two different reads, a folder gone between them — is left out of
          # the text rather than a KeyError on every editor render. The layout's own totality
          # argument (its header), applied to the export.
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
      # A COVER THE PICKER CANNOT NAME IS SAID OUT LOUD RATHER THAN DROPPED SILENTLY: the file is
      # outside the project folder (a hero chosen before the folder moved), so there is no path to
      # write, and a reader who pastes this text elsewhere should know why their cover did not come.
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
