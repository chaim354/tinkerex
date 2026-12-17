require "test_helper"
require Rails.root.join("db/migrate/20261217200000_restore_shelf_views_and_groups").to_s

# The migration is driven directly (`.new.up`), not through the migrator: the test database is
# loaded from db/schema.rb, so it is already past it. Each test first walks the database back with
# the migration's own `down`, which leaves it as DropShelfViewsAndGroups did: no `shelf_groups`
# table and neither column on `shelves`.
#
# THE CLAIM: a database that lost shelf views and groups gets back what the app's models need, and
# a shelf that lived through both migrations keeps its name and place.
class RestoreShelfViewsAndGroupsMigrationTest < ActiveSupport::TestCase
  # A shelf as it stands between the two migrations, through no app model: the app's Shelf names
  # columns the database does not have then.
  class ShelfRow < ActiveRecord::Base
    self.table_name = "shelves"
  end

  setup do
    @user = User.create!(email: "restored-shelves@example.com", password: "correct horse battery")
    migrate(:down)
  end

  # The transaction's rollback restores the schema but not the column caches, so every test leaves
  # the table in place, as the next test in this process expects.
  teardown do
    migrate(:up) unless connection.table_exists?(:shelf_groups)
  end

  test "up brings the table, both columns and both indexes back, and a shelf keeps its name and position" do
    shelf = ShelfRow.create!(user_id: @user.id, name: "laser", position: 7)

    migrate(:up)

    assert connection.table_exists?(:shelf_groups)
    assert connection.column_exists?(:shelves, :default_view, :string)
    assert connection.column_exists?(:shelves, :shelf_group_id, :integer)
    assert connection.index_exists?(:shelves, :shelf_group_id)
    assert connection.index_exists?(:shelf_groups, [ :user_id, :name ], unique: true)
    row = Shelf.find(shelf.id)
    assert_equal [ "laser", 7, @user.id ], [ row.name, row.position, row.user_id ]
    assert_nil row.default_view
    assert_nil row.shelf_group_id
  end

  test "the app's shelf and group save on what up builds" do
    migrate(:up)

    group = @user.shelf_groups.create!(name: "Fabrication")
    shelf = @user.shelves.create!(name: "laser", default_view: "list", shelf_group: group)

    assert_equal [ "list", group.id ], Shelf.find(shelf.id).values_at(:default_view, :shelf_group_id)
    assert_equal [ shelf ], group.shelves.to_a
  end

  test "down takes the table, both columns and the index away again" do
    migrate(:up)
    migrate(:down)

    assert_not connection.table_exists?(:shelf_groups)
    assert_not connection.column_exists?(:shelves, :shelf_group_id)
    assert_not connection.column_exists?(:shelves, :default_view)
    assert_not connection.index_exists?(:shelves, :shelf_group_id)
  end

  private
    def connection = ActiveRecord::Base.connection

    def migrate(direction)
      ActiveRecord::Migration.suppress_messages { RestoreShelfViewsAndGroups.new.public_send(direction) }
      connection.schema_cache.clear!
      [ ShelfRow, Shelf, ShelfGroup ].each(&:reset_column_information)
    end
end
