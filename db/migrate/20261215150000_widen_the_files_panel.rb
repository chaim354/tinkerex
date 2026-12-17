# frozen_string_literal: true

# Files holds every folder of the project now and is full width by default. A saved layout wrote
# every panel's width, defaults included, so a project saved while Files was half by default
# would draw the whole folder in one narrow column. That stored `half` becomes `full`; a maker
# who wants half can choose it again. `down` does nothing: the earlier width is not kept.
class WidenTheFilesPanel < ActiveRecord::Migration[8.1]
  class Project < ActiveRecord::Base
    self.table_name = "projects"
    self.inheritance_column = nil
  end

  def up
    Project.where.not(panels: nil).find_each do |project|
      panels = project.panels
      next unless panels.is_a?(Hash) && panels["widths"].is_a?(Hash) && panels["widths"]["attachments"] == "half"

      project.update_columns(panels: panels.merge("widths" => panels["widths"].merge("attachments" => "full")))
    end
  end

  def down; end
end
