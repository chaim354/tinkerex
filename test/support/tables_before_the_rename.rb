require Rails.root.join("db/migrate/20261209200000_drop_maker_prefix")

# A migration written before 20261209200000 addresses the app's tables by their `maker_` names, in
# raw SQL and in the stand-in models it defines for itself. Migrations are history and are not
# rewritten, so a test that runs one gives it the database it was written for: the tables carry
# the prefix for the length of the block and lose it again afterwards.
#
#   before_the_rename { SeedPcbFilingRules.new.up }
#
# Set rows up and read them back OUTSIDE the block, through the real models.
module TablesBeforeTheRename
  def before_the_rename
    connection = ActiveRecord::Base.connection
    rename_tables(connection) { |name| [ name, "maker_#{name}" ] }
    yield
  ensure
    rename_tables(connection) { |name| [ "maker_#{name}", name ] }
  end

  private
    # Only tables that exist: a migration under test may drop or create one inside the block.
    def rename_tables(connection)
      existing = connection.tables.to_set
      DropMakerPrefix::TABLES.each do |name|
        from, to = yield(name)
        next unless existing.include?(from)

        connection.execute("ALTER TABLE #{connection.quote_table_name(from)} RENAME TO #{connection.quote_table_name(to)}")
      end
      connection.schema_cache.clear!
    end
end
