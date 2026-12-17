require "test_helper"
require Rails.root.join("db/migrate/20261215150000_widen_the_files_panel").to_s

# Driven directly (`.new.up`), not through the migrator: the test database is loaded from
# db/schema.rb, so it is already past it. `down` changes nothing, and is called first only to
# hold the house shape.
#
# THE CLAIM: a stored `half` for Files, written by a Save while half was Files' default, becomes
# `full`, and nothing else in the column moves.
class WidenTheFilesPanelMigrationTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "widen@example.com", password: "correct horse battery")
    WidenTheFilesPanel.new.down
  end

  test "a stored half for Files becomes full, and nothing else in the column moves" do
    stored = { "order" => %w[readme attachments tasks], "hidden" => %w[tasks],
               "widths" => { "attachments" => "half", "readme" => "full", "tasks" => "half" },
               "titles" => { "attachments" => "Stuff" } }
    project = project_with(stored)
    stamped = 3.days.ago.change(usec: 0)
    project.update_columns(updated_at: stamped)

    WidenTheFilesPanel.new.up

    project.reload
    assert_equal stored.merge("widths" => { "attachments" => "full", "readme" => "full", "tasks" => "half" }),
                 project.panels
    assert_equal stamped, project.updated_at, "a layout the migration widens is not an edit"
  end

  test "a project with no widths, or Files already full, is not written" do
    none = project_with({ "order" => %w[attachments readme] })
    full = project_with({ "widths" => { "attachments" => "full", "tasks" => "half" } })
    blank = project_with(nil)
    stamped = 3.days.ago.change(usec: 0)
    [ none, full, blank ].each { |p| p.update_columns(updated_at: stamped) }

    WidenTheFilesPanel.new.up

    assert_equal({ "order" => %w[attachments readme] }, none.reload.panels)
    assert_equal({ "widths" => { "attachments" => "full", "tasks" => "half" } }, full.reload.panels)
    assert_nil blank.reload.panels
    [ none, full, blank ].each { |p| assert_equal stamped, p.updated_at }
  end

  private

  def project_with(panels)
    project = @user.projects.create!(name: "P#{SecureRandom.hex(3)}")
    project.update_columns(panels:)
    project
  end
end
