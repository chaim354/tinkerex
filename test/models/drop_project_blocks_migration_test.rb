require "test_helper"
require Rails.root.join("db/migrate/20261215120000_drop_project_blocks").to_s

# The migration is driven directly (`.new.up`), not through the migrator: the test database is
# loaded from db/schema.rb, so it is already past it. Each test first walks the database back with
# the migration's own `down`, which rebuilds the empty table, and writes its rows through the
# migration's own Block class, because the app no longer has a model for them.
class DropProjectBlocksMigrationTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "blocks@example.com", password: "correct horse battery")
    @project = @user.projects.create!(name: "Lamp")
    migrate(:down)
  end

  test "text and link blocks become one Log entry, read back through the real model" do
    block(kind: "text", heading: "Why walnut", body: "It machines cleanly.\nAnd it oils well.")
    block(kind: "link", heading: "Supplier", url: "https://example.com/walnut", line: "Ten percent off")
    block(kind: "file", node_id: "n-file")

    assert_difference -> { @project.build_log_entries.count }, 1 do
      migrate(:up)
    end

    entry = @project.build_log_entries.sole
    assert_equal "note", entry.entry_type
    assert_equal @user, entry.user
    text = BuildLogEntry.find(entry.id).body.to_plain_text
    [ DropProjectBlocks::LEAD, "Why walnut", "It machines cleanly.", "And it oils well.",
      "Supplier: https://example.com/walnut", "Ten percent off" ].each do |line|
      assert_includes text, line
    end
  end

  test "a project with only image and file blocks gets no entry" do
    block(kind: "image", node_id: "n-image", caption: "The lamp")
    block(kind: "file", node_id: "n-file")

    assert_no_difference -> { BuildLogEntry.count } do
      migrate(:up)
    end
  end

  test "block keys leave every stored map, and updated_at stays where it was" do
    stored = { "order" => [ "block:abc", "readme" ], "hidden" => [ "block:abc" ],
               "widths" => { "block:abc" => "half", "readme" => "full" } }
    stamp = 3.days.ago.change(usec: 0)
    @project.update_columns(panels: stored, updated_at: stamp)

    migrate(:up)

    @project.reload
    assert_equal({ "order" => [ "readme" ], "hidden" => [], "widths" => { "readme" => "full" } }, @project.panels)
    assert_equal stamp, @project.updated_at
  end

  test "up drops the table and down brings it back empty" do
    block(kind: "text", body: "Gone after up.")

    migrate(:up)
    assert_not connection.table_exists?("project_blocks")

    migrate(:down)
    assert connection.table_exists?("project_blocks")
    assert_equal 0, connection.select_value("SELECT COUNT(*) FROM project_blocks").to_i
  end

  test "HTML in a block's body arrives in the entry as text, not markup" do
    block(kind: "text", heading: "<b>Bold</b>", body: "<script>alert(1)</script>")

    migrate(:up)

    body = BuildLogEntry.find(@project.build_log_entries.sole.id).body
    assert_includes body.to_plain_text, "<script>alert(1)</script>"
    assert_includes body.to_plain_text, "<b>Bold</b>"
    assert_empty body.body.fragment.source.css("script, b"), "a tag in the block became markup"
  end

  private
    def connection = ActiveRecord::Base.connection

    def migrate(direction)
      ActiveRecord::Migration.suppress_messages { DropProjectBlocks.new.public_send(direction) }
      connection.schema_cache.clear!
      DropProjectBlocks::Block.reset_column_information
    end

    def block(kind:, **fields)
      DropProjectBlocks::Block.create!(project_id: @project.id, user_id: @user.id, kind:,
                                       key: SecureRandom.hex(6), **fields)
    end
end
