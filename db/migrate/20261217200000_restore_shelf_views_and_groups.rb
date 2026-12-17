# frozen_string_literal: true

# Folder panels are back on the project page (the owner's call on 2026-12-17, the day the page
# without them was deployed), and with them the two shelf settings that arrange them: a shelf's
# view, which is how its folder's panel opens, and a shelf group, which puts its shelves' panels
# under one heading. DropShelfViewsAndGroups took both away two days earlier. That migration stays
# as it is (a migration is history), so a database that ran it gets the table and the columns back
# here, empty: what they held is not recoverable from the database.
#
# The columns are written in the order db/schema.rb lists them, so a database that migrates and one
# loaded from the schema hold `shelf_groups` alike.
class RestoreShelfViewsAndGroups < ActiveRecord::Migration[8.1]
  def up
    create_table :shelf_groups do |t|
      t.datetime :created_at, null: false
      t.string :name, null: false
      t.integer :position, default: 0, null: false
      t.datetime :updated_at, null: false
      t.integer :user_id, null: false
      t.index [ :user_id, :name ], unique: true
    end
    add_column :shelves, :default_view, :string
    add_column :shelves, :shelf_group_id, :integer
    add_index :shelves, :shelf_group_id
  end

  def down
    remove_index :shelves, :shelf_group_id
    remove_column :shelves, :shelf_group_id
    remove_column :shelves, :default_view
    drop_table :shelf_groups
  end
end
