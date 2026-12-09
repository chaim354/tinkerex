require "test_helper"
require_relative "../support/tables_before_the_rename"
require Dir[Rails.root.join("db/migrate/*_add_revision_to_maker_addon_files.rb")].first

# Drives the migration's `up` against real pre-existing rows rather than trusting the backfill by
# reading it. Same shape as create_maker_addon_state_revisions_migration_test.rb, whose header
# carries the argument for `down` then `up` (never a second bare `up`, which fails on the DDL
# before reaching the backfill) and for resetting the column cache around both calls.
#
# THE STATES SIT AT REVISIONS 3 AND 2, NEVER 1, AND THAT IS THE WHOLE TEST. The column defaults to
# 1, so a row whose state is at revision 1 reads 1 whether or not the backfill ran: "skip the
# UPDATE" would stay green (§15, default equals expected). Two states at two different numbers also
# refuse a backfill that stamps one value on every row; the UPDATE must be correlated, each row
# taking its own state's number.
class AddRevisionToMakerAddonFilesMigrationTest < ActiveSupport::TestCase
  include TablesBeforeTheRename

  setup { @user = User.create!(email: "addon-file-revision-migration@example.com") }

  # THE ROLLBACK RESTORES THE SCHEMA, NOT THE CONNECTION'S PREPARED STATEMENTS. `up` re-adds
  # `revision` at the END of the table, where db/schema.rb's load put it between `position` and
  # `role`. The fixture rollback brings the dump's order back, but a statement prepared in between
  # keeps the column names it first reported, so the next identical query in this process reads
  # SHIFTED values: library_output_test.rb went red with `[2026, 2026]` (the `updated_at` text) on
  # seeds 2, 6 and 7. `reset_column_information` clears this connection's statement cache, and a
  # teardown runs BEFORE the fixture rollback, so nothing is prepared again until the order is the
  # dump's.
  teardown { AddonFile.reset_column_information }

  test "backfills every existing row with its own state's current revision" do
    twice = @user.addon_states.create!(addon_key: "boxes", name: "revised twice", data: {}, revision: 3)
    once = @user.addon_states.create!(addon_key: "boxes", name: "revised once", data: {}, revision: 2)
    rows = [
      twice.files.create!(node_id: "n-twice-a", role: "output", position: 0),
      twice.files.create!(node_id: "n-twice-b", role: "output", position: 1),
      once.files.create!(node_id: "n-once", role: "output", position: 0)
    ]

    migration = AddRevisionToMakerAddonFiles.new
    ActiveRecord::Migration.suppress_messages { before_the_rename { migration.down } }
    AddonFile.reset_column_information
    ActiveRecord::Migration.suppress_messages { before_the_rename { migration.up } }
    AddonFile.reset_column_information

    assert_equal [ 3, 3, 2 ], rows.map { |row| AddonFile.find(row.id).revision }
  end
end
