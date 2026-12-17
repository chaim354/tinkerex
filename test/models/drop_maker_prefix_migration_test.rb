require "test_helper"
require_relative "../support/tables_before_the_rename"
require Rails.root.join("db/migrate/20261215120000_drop_project_blocks").to_s
require Rails.root.join("db/migrate/20261215160000_drop_shelf_views_and_groups").to_s

# The migration is driven directly (`.new.up`), not through the migrator: the test database is
# loaded from db/schema.rb, so it is already past it. Each test first walks the database back with
# the migration's own `down`, and the first test checks by raw SQL that `down` really produced the
# prefixed tables, indexes and class names that `up` is then asked to remove.
class DropMakerPrefixMigrationTest < ActiveSupport::TestCase
  HAND_NAMED_INDEX = "index_maker_file_attachments_uniqueness"

  setup do
    @user = User.create!(email: "rename@example.com", password: "correct horse battery")
    @project = @user.projects.create!(name: "Lamp")
    @item = @user.items.create!(title: "Bracket")
    @task = @user.tasks.create!(title: "Print it", taskable: @item)
    @tag = @user.tags.create!(name: "walnut")
    @tagging = Tagging.create!(user: @user, tag: @tag, taggable: @project)
    @entry = @project.build_log_entries.create!(user: @user, body: "Glued the base.", logged_at: Time.current)
  end

  test "up renames every table and index and strips Maker:: from every stored class name" do
    migrate(:down)

    assert_includes connection.tables, "maker_tasks"
    assert_not_includes connection.tables, "tasks"
    assert_includes index_names("maker_file_attachments"), HAND_NAMED_INDEX
    assert_includes index_names("maker_tasks"), "index_maker_tasks_on_user_id_and_status"
    assert_equal "Maker::Item", type_of("maker_tasks", "taskable_type", @task.id)
    assert_equal "Maker::Project", type_of("maker_taggings", "taggable_type", @tagging.id)
    assert_equal [ "Maker::BuildLogEntry" ], record_types("action_text_rich_texts", @entry.id)

    migrate(:up)

    assert_empty connection.tables.grep(/\Amaker_/), "tables still carrying the prefix"
    prefixed = DropMakerPrefix::TABLES.flat_map { |name| index_names(name) }.grep(/maker_/)
    assert_empty prefixed, "indexes still carrying the prefix"
    assert_includes index_names("file_attachments"), HAND_NAMED_INDEX.sub("maker_", "")
    assert_equal "Item", type_of("tasks", "taskable_type", @task.id)
    assert_equal "Project", type_of("taggings", "taggable_type", @tagging.id)
    assert_equal [ "BuildLogEntry" ], record_types("action_text_rich_texts", @entry.id)

    # The rows are reachable through the models again, and each still names its owner.
    assert_equal @item, Task.find(@task.id).taskable
    assert_equal @project, Tagging.find(@tagging.id).taggable
    assert_equal "Glued the base.", BuildLogEntry.find(@entry.id).body.to_plain_text
  end

  test "up leaves a class name that merely starts with the same letters alone" do
    migrate(:down)
    connection.execute("UPDATE action_text_rich_texts SET record_type = 'Makerspace::Thing' WHERE record_id = #{@entry.id}")

    migrate(:up)

    assert_equal [ "Makerspace::Thing" ], record_types("action_text_rich_texts", @entry.id)
  end

  test "down puts the prefix back on exactly the class names up strips" do
    connection.execute("UPDATE action_text_rich_texts SET record_type = 'Stranger' WHERE record_id = #{@entry.id}")

    migrate(:down)

    assert_equal [ "Stranger" ], record_types("action_text_rich_texts", @entry.id),
                 "a class name the app never stored with the prefix must not gain it"
    assert_equal "Maker::Item", type_of("maker_tasks", "taskable_type", @task.id)

    migrate(:up)
    assert_equal @item, Task.find(@task.id).taskable
  end

  private
    def connection = ActiveRecord::Base.connection

    # The database this migration was written for: `project_blocks` and `shelf_groups` are among its
    # TABLES, and later migrations (DropProjectBlocks, DropShelfViewsAndGroups) dropped them, so
    # walking back past this one walks those back first. The test's transaction rolls them all away.
    def migrate(direction)
      ActiveRecord::Migration.suppress_messages do
        DropProjectBlocks.new.down if direction == :down && !connection.table_exists?("project_blocks")
        DropShelfViewsAndGroups.new.down if direction == :down && !connection.table_exists?("shelf_groups")
        DropMakerPrefix.new.public_send(direction)
      end
      connection.schema_cache.clear!
    end

    def index_names(table) = connection.indexes(table).map(&:name)

    def type_of(table, column, id)
      connection.select_value("SELECT #{column} FROM #{table} WHERE id = #{id.to_i}")
    end

    def record_types(table, record_id)
      connection.select_values("SELECT record_type FROM #{table} WHERE record_id = #{record_id.to_i}")
    end
end
