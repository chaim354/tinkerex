# frozen_string_literal: true

# A folder left off the public page is a hidden folder PANEL again: a `folder:<node id>` key in
# `panels["hidden"]`, which is what Project::Publication::HiddenFolders reads. For two days it was
# a column of its own, `projects.hidden_folder_ids`, set from a checklist in the Publishing tab
# (AddHiddenFolderIdsToProjects). Folder panels are back, so the column goes.
#
# EVERY FOLDER THE COLUMN HIDES STAYS HIDDEN. Its key joins the stored hidden list before the
# column is dropped, so a folder ticked in that checklist is never published by this migration. It
# also leaves the maker's own page until the layout editor shows it again, because that is what a
# hidden panel means; erring that way cannot publish anything.
#
# A project with no stored layout gets one holding only the hidden list. With no `hidden` stored
# nothing is hidden (Project::PanelLayout.layout_for), so that takes no other panel off the page.
#
# `update_columns`, because a layout this migration rewrites is not an edit: `updated_at` is what
# the project list and the public feed sort on.
#
# `down` copies the folder keys back into the column, as AddHiddenFolderIdsToProjects did, so a
# database walked back to the code that reads the column publishes no hidden folder either.
class ReturnHiddenFoldersToTheLayout < ActiveRecord::Migration[8.1]
  class Project < ActiveRecord::Base
    self.table_name = "projects"
    self.inheritance_column = nil
  end

  PREFIX = "folder:"

  def up
    Project.reset_column_information
    Project.where.not(hidden_folder_ids: nil).find_each do |project|
      keys = folder_keys(project.hidden_folder_ids)
      next if keys.empty?

      panels = project.panels.is_a?(Hash) ? project.panels : {}
      stored = Array(panels["hidden"]).map(&:to_s)
      hidden = (stored + keys).uniq
      project.update_columns(panels: panels.merge("hidden" => hidden)) unless hidden == stored
    end
    remove_column :projects, :hidden_folder_ids
  end

  def down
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

  private
    # The column is JSON nothing validated on the way in, so anything but a list hides nothing.
    def folder_keys(raw)
      return [] unless raw.is_a?(Array)

      raw.map(&:to_s).reject(&:empty?).map { |id| "#{PREFIX}#{id}" }
    end
end
