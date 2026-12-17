# frozen_string_literal: true

# A shelf's view chose how its folder's panel opened on a project page, and a shelf group put its
# shelves' panels under one heading. A project page has no folder panels now, so neither setting
# does anything. Shelves themselves, their extensions and filing are untouched.
class DropShelfViewsAndGroups < ActiveRecord::Migration[8.1]
  def up
    remove_index :shelves, :shelf_group_id
    remove_column :shelves, :shelf_group_id
    remove_column :shelves, :default_view
    drop_table :shelf_groups
  end

  def down
    create_table :shelf_groups do |t|
      t.string :name, null: false
      t.integer :position, default: 0, null: false
      t.integer :user_id, null: false
      t.timestamps
      t.index [ :user_id, :name ], unique: true
    end
    add_column :shelves, :default_view, :string
    add_column :shelves, :shelf_group_id, :integer
    add_index :shelves, :shelf_group_id
  end
end
