# frozen_string_literal: true

# Which of a project's top-level folders are left off its public page moves off the layout
# (`panels["hidden"]` held `folder:<node id>` keys) onto its own column, so a layout save can
# never publish a folder. Every folder hidden when this runs stays hidden. `panels` is not
# rewritten: its read is total and drops keys that no longer mean anything.
class AddHiddenFolderIdsToProjects < ActiveRecord::Migration[8.1]
  class Project < ActiveRecord::Base
    self.table_name = "projects"
    self.inheritance_column = nil
  end

  PREFIX = "folder:"

  def up
    add_column :projects, :hidden_folder_ids, :json
    Project.reset_column_information
    Project.where.not(panels: nil).find_each do |project|
      panels = project.panels
      next unless panels.is_a?(Hash)

      ids = Array(panels["hidden"]).map(&:to_s).select { |key| key.start_with?(PREFIX) }
                                   .map { |key| key.delete_prefix(PREFIX) }.reject(&:empty?).uniq
      project.update_columns(hidden_folder_ids: ids) if ids.any?
    end
  end

  def down
    remove_column :projects, :hidden_folder_ids
  end
end
