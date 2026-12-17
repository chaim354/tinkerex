require "test_helper"
require Rails.root.join("db/migrate/20261215140000_add_hidden_folder_ids_to_projects").to_s

# The migration is driven directly (`.new.up`), not through the migrator: the test database is
# loaded from db/schema.rb, so it is already past it. Each test first walks the database back with
# the migration's own `down`, which drops the column, and writes `panels` through the migration's
# own Project class.
#
# THE CLAIM: a folder hidden from visitors before this runs stays hidden after it. Until now a
# `folder:<id>` key in `panels["hidden"]` was what left a folder off the public page and the bundle.
class AddHiddenFolderIdsToProjectsMigrationTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "hidden-folders@example.com", password: "correct horse battery")
    migrate(:down)
  end

  # The transaction's rollback restores the schema but not the column caches, so every test leaves
  # the column in place, as the next test in this process expects.
  teardown do
    migrate(:up) unless connection.column_exists?(:projects, :hidden_folder_ids)
  end

  test "every folder key in the stored hidden list is copied, and panels and updated_at stay as they were" do
    stamp = 3.days.ago.change(usec: 0)
    panels = { "hidden" => [ "folder:abc", "bom", "folder:def" ] }
    project = project_with(panels:, updated_at: stamp)

    migrate(:up)

    project = Project.find(project.id)
    assert_equal %w[abc def], project.hidden_folder_ids
    assert_equal panels, project.panels
    assert_equal stamp, project.updated_at
  end

  test "a project with no panels, no hidden list or a panels that is not a Hash hides no folder" do
    none = project_with(panels: nil)
    no_hidden = project_with(panels: { "order" => %w[tasks] })
    not_a_hash = project_with(panels: [ "folder:abc" ])

    migrate(:up)

    [ none, no_hidden, not_a_hash ].each do |project|
      assert_equal [], Project.find(project.id).hidden_folder_ids, project.name
    end
  end

  test "up adds the column and down takes it away" do
    migrate(:up)
    assert connection.column_exists?(:projects, :hidden_folder_ids, :json)

    migrate(:down)
    assert_not connection.column_exists?(:projects, :hidden_folder_ids)
  end

  private
    def connection = ActiveRecord::Base.connection

    def migrate(direction)
      ActiveRecord::Migration.suppress_messages { AddHiddenFolderIdsToProjects.new.public_send(direction) }
      connection.schema_cache.clear!
      AddHiddenFolderIdsToProjects::Project.reset_column_information
      Project.reset_column_information
    end

    # Created through the app's model (slug, defaults), then given its layout through the
    # migration's own class, because the app's model knows a column the database does not have yet.
    def project_with(panels:, updated_at: nil)
      project = @user.projects.create!(name: "Lamp #{SecureRandom.hex(2)}")
      row = AddHiddenFolderIdsToProjects::Project.find(project.id)
      row.update_columns({ panels:, updated_at: }.compact.merge(panels:))
      project
    end
end
