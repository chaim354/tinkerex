# The app's models no longer sit in a Maker namespace. Their tables lose the `maker_` prefix, the
# indexes on them lose it too, and the class names stored in polymorphic type columns lose their
# "Maker::".
#
# No model is named here: a migration must keep running after the classes it describes change.
class DropMakerPrefix < ActiveRecord::Migration[8.1]
  TABLES = %w[
    addon_files addon_state_revisions addon_states bom_lines boms build_log_entries calculations
    collection_items collections connections file_attachments file_links filing_rules
    inventory_items inventory_transactions items locations models notes pins previews print_runs
    project_blocks projects release_files releases repo_edits sheets shelf_groups shelves
    stack_exclusions suppliers taggings tags tasks
  ].freeze

  # Columns that hold a model's class name.
  TYPE_COLUMNS = {
    "file_attachments" => "attachable_type",
    "taggings" => "taggable_type",
    "tasks" => "taskable_type",
    "active_storage_attachments" => "record_type",
    "action_text_rich_texts" => "record_type"
  }.freeze

  # The class names those columns can hold, spelled out so `down` restores exactly these and
  # leaves any other record type alone.
  CLASS_NAMES = %w[
    AddonFile AddonState AddonStateRevision Bom BomLine BuildLogEntry Calculation Collection
    CollectionItem Connection FileAttachment FileLink FilingRule InventoryItem InventoryTransaction
    Item Location Model Note Pin Preview PrintRun Project ProjectBlock Release ReleaseFile RepoEdit
    Sheet Shelf ShelfGroup StackExclusion Supplier Tag Tagging Task
  ].freeze

  def up
    TABLES.each { |name| rename_table "maker_#{name}", name }

    # rename_table renames an index only when its name is the default for its columns. The ones
    # named by hand keep the old prefix unless they are renamed here.
    TABLES.each do |name|
      connection.indexes(name).each do |index|
        rename_index name, index.name, index.name.sub("maker_", "") if index.name.include?("maker_")
      end
    end

    TYPE_COLUMNS.each do |table, column|
      execute "UPDATE #{table} SET #{column} = SUBSTR(#{column}, 8) WHERE #{column} LIKE 'Maker::%'"
    end
  end

  def down
    names = CLASS_NAMES.map { |name| connection.quote(name) }.join(", ")
    TYPE_COLUMNS.each do |table, column|
      execute "UPDATE #{table} SET #{column} = 'Maker::' || #{column} WHERE #{column} IN (#{names})"
    end

    TABLES.each do |name|
      connection.indexes(name).each do |index|
        next unless index.name.match?(/\A(index|idx)_#{name}_/)

        rename_index name, index.name, index.name.sub(/\A(index|idx)_/) { "#{Regexp.last_match(1)}_maker_" }
      end
    end

    TABLES.each { |name| rename_table name, "maker_#{name}" }
  end
end
