require "test_helper"
require Rails.root.join("db/migrate/20261217201000_return_hidden_folders_to_the_layout").to_s

# The migration is driven directly (`.new.up`), not through the migrator: the test database is
# loaded from db/schema.rb, so it is already past it. Each test first walks the database back with
# the migration's own `down`, which brings the column back, and writes the column through the
# migration's own Project class, because the app's model no longer knows it.
#
# THE CLAIM: a folder the column hid from visitors is in the stored hidden list after this runs, so
# dropping the column publishes nothing.
class ReturnHiddenFoldersToTheLayoutMigrationTest < ActiveSupport::TestCase
  Row = ReturnHiddenFoldersToTheLayout::Project

  setup do
    @user = User.create!(email: "returned-folders@example.com", password: "correct horse battery")
    migrate(:down)
  end

  # The transaction's rollback restores the schema but not the column caches, so every test leaves
  # the column gone, as the next test in this process expects.
  teardown do
    migrate(:up) if connection.column_exists?(:projects, :hidden_folder_ids)
  end

  test "every folder the column hides joins the stored hidden list, and the rest of the layout and updated_at stay" do
    stamp = 3.days.ago.change(usec: 0)
    panels = { "order" => %w[readme attachments folder:abc tasks], "hidden" => %w[bom],
               "widths" => { "folder:abc" => "half" }, "views" => { "folder:abc" => "list" } }
    project = project_with(panels:, hidden_folder_ids: %w[abc def], updated_at: stamp)

    migrate(:up)

    row = Row.find(project.id)
    assert_equal panels.merge("hidden" => %w[bom folder:abc folder:def]), row.panels
    assert_equal stamp, row.updated_at, "a layout the migration rewrites is not an edit"
  end

  test "a folder already in the hidden list is not written a second time" do
    panels = { "hidden" => %w[folder:abc bom] }
    project = project_with(panels:, hidden_folder_ids: %w[abc abc])

    migrate(:up)

    assert_equal panels, Row.find(project.id).panels
  end

  test "a project with no stored layout gets one that holds only its hidden folders" do
    none = project_with(panels: nil, hidden_folder_ids: %w[abc])
    not_a_hash = project_with(panels: [ "bom" ], hidden_folder_ids: %w[def])

    migrate(:up)

    assert_equal({ "hidden" => %w[folder:abc] }, Row.find(none.id).panels)
    assert_equal({ "hidden" => %w[folder:def] }, Row.find(not_a_hash.id).panels)
  end

  test "a project that hides no folder is not written" do
    stamp = 3.days.ago.change(usec: 0)
    unset = project_with(panels: nil, hidden_folder_ids: nil, updated_at: stamp)
    empty = project_with(panels: { "hidden" => %w[bom] }, hidden_folder_ids: [], updated_at: stamp)
    blank = project_with(panels: { "order" => %w[tasks] }, hidden_folder_ids: [ "" ], updated_at: stamp)
    not_a_list = project_with(panels: nil, hidden_folder_ids: { "abc" => true }, updated_at: stamp)

    migrate(:up)

    assert_nil Row.find(unset.id).panels
    assert_equal({ "hidden" => %w[bom] }, Row.find(empty.id).panels)
    assert_equal({ "order" => %w[tasks] }, Row.find(blank.id).panels)
    assert_nil Row.find(not_a_list.id).panels
    [ unset, empty, blank, not_a_list ].each { |p| assert_equal stamp, Row.find(p.id).updated_at }
  end

  test "up drops the column, and down brings it back holding the folders the layout hides" do
    project = project_with(panels: { "hidden" => %w[bom] }, hidden_folder_ids: %w[abc])

    migrate(:up)
    assert_not connection.column_exists?(:projects, :hidden_folder_ids)

    migrate(:down)
    assert connection.column_exists?(:projects, :hidden_folder_ids, :json)
    assert_equal %w[abc], Row.find(project.id).hidden_folder_ids
  end

  # The other half of the claim, through the app: the public page's own reader calls the folder
  # hidden once the column is gone.
  test "the app reads a returned folder as hidden from visitors" do
    project = project_with(panels: nil, hidden_folder_ids: %w[abc])

    migrate(:up)

    layout = Project.find(project.id).panel_layout(folders: [ [ "abc", false ] ])
    assert layout.hidden?("folder:abc")
  end

  private
    def connection = ActiveRecord::Base.connection

    def migrate(direction)
      ActiveRecord::Migration.suppress_messages { ReturnHiddenFoldersToTheLayout.new.public_send(direction) }
      connection.schema_cache.clear!
      Row.reset_column_information
      Project.reset_column_information
    end

    # Created through the app's model (slug, defaults), then given its layout and its hidden
    # folders through the migration's own class.
    def project_with(panels:, hidden_folder_ids: nil, updated_at: nil)
      project = @user.projects.create!(name: "Lamp #{SecureRandom.hex(2)}")
      Row.find(project.id).update_columns({ updated_at: }.compact.merge(panels:, hidden_folder_ids:))
      project
    end
end
