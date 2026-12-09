# What the project's type hides that still holds rows. A kind's preset hides panels, and a hidden
# panel's rows stay in the database with nothing on the page pointing at them. The hub renders one
# "Also in this project: …" line from this, each item linking to the panel's own page or to the
# layout editor's Show control.
#
# The preset's hiding only, never the maker's: a panel the maker hid was hidden on purpose, and
# its way back is the editor's Show control. This also keeps hiding a panel free of queries
# (page_query_budget_test.rb compares the two layouts).
#
# The editor link lands on a ghosted, empty panel: ProjectsController#show skips a hidden panel's
# loads in edit mode too, so the rows appear only once the maker presses Show and saves.
#
# An empty panel is not listed. At most one COUNT per preset-hidden panel (two for the BOM), and
# none for Sheets, whose rows the page always loads (pass them as `sheets:`). Never touches the
# port.
class Project::HiddenRows
  # `count` is the rows the panel holds; `sheet_id` names the one sheet when there is exactly one,
  # whose page is then the panel's own page.
  Entry = Data.define(:key, :count, :sheet_id) do
    def initialize(key:, count:, sheet_id: nil) = super
  end

  # The fixed panels whose rows a maker makes, in the page's default order. Files, Photos, Models
  # and Schematics are not here: the first two cannot be hidden (Project::Kind::ALWAYS), and the
  # last two show what the folder holds, which the Library shows too.
  COUNTED = %w[build_log tasks bom wiring releases sheets calculations].freeze

  def self.for(project:, layout:, sheets: nil)
    hidden = Project::Kind.preset_hidden(kind: project.kind, overrides: project[:panels])
    COUNTED.select { |key| hidden.include?(key) && layout.hidden?(key) }
           .filter_map { |key| entry_for(project, key, sheets) }
  end

  def self.entry_for(project, key, sheets)
    if key == "sheets"
      ids = sheets ? sheets.map(&:id) : project.sheets.pluck(:id)
      return ids.empty? ? nil : Entry.new(key:, count: ids.size, sheet_id: (ids.first if ids.one?))
    end

    count = case key
    when "build_log"    then project.build_log_entries.count
    when "tasks"        then project.tasks.count
    # The latest revision's lines, the one definition the panel and the BOM page both read.
    when "bom"          then project.current_bom&.lines&.count.to_i
    when "wiring"       then project.connections.count
    when "releases"     then project.releases.count
    when "calculations" then project.calculations.count
    end
    count.positive? ? Entry.new(key:, count:) : nil
  end
  private_class_method :entry_for
end
