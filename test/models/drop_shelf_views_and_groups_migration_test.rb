require "test_helper"
require Rails.root.join("db/migrate/20261215160000_drop_shelf_views_and_groups").to_s

# The migration is driven directly (`.new.up`), not through the migrator: the test database is
# loaded from db/schema.rb, so it is already past it, and past RestoreShelfViewsAndGroups, which
# brought the table and both columns back two days later. So a test starts on the database `up`
# was written for, with the table and the columns in place.
#
# THE CLAIM: a shelf's view and group go, the shelf does not. Its name is a folder in every project
# and the key filing rules join on, so a shelf that had a view and a group keeps its name and place.
class DropShelfViewsAndGroupsMigrationTest < ActiveSupport::TestCase
  # The rows as they stood before `up`, through no app model, so a test says only what the
  # database holds.
  class GroupRow < ActiveRecord::Base
    self.table_name = "shelf_groups"
  end

  class ShelfRow < ActiveRecord::Base
    self.table_name = "shelves"
  end

  setup do
    @user = User.create!(email: "shelves@example.com", password: "correct horse battery")
  end

  # The transaction's rollback restores the schema but not the column caches, so every test leaves
  # the table in place, as the next test in this process expects.
  teardown do
    migrate(:down) unless connection.table_exists?(:shelf_groups)
  end

  test "up drops the table and both columns, and a shelf keeps its name and position" do
    group = GroupRow.create!(user_id: @user.id, name: "Fabrication", position: 0)
    shelf = ShelfRow.create!(user_id: @user.id, name: "laser", position: 7,
                             default_view: "list", shelf_group_id: group.id)

    migrate(:up)

    assert_not connection.table_exists?(:shelf_groups)
    assert_not connection.column_exists?(:shelves, :shelf_group_id)
    assert_not connection.column_exists?(:shelves, :default_view)
    assert_not connection.index_exists?(:shelves, :shelf_group_id)
    row = Shelf.find(shelf.id)
    assert_equal [ "laser", 7, @user.id ], [ row.name, row.position, row.user_id ]
  end

  test "down brings the table, both columns and the index back" do
    migrate(:up)
    migrate(:down)

    assert connection.table_exists?(:shelf_groups)
    assert connection.column_exists?(:shelves, :default_view, :string)
    assert connection.column_exists?(:shelves, :shelf_group_id, :integer)
    assert connection.index_exists?(:shelves, :shelf_group_id)
    assert connection.index_exists?(:shelf_groups, [ :user_id, :name ], unique: true)
  end

  private
    def connection = ActiveRecord::Base.connection

    def migrate(direction)
      ActiveRecord::Migration.suppress_messages { DropShelfViewsAndGroups.new.public_send(direction) }
      connection.schema_cache.clear!
      [ GroupRow, ShelfRow, Shelf ].each(&:reset_column_information)
    end
end
