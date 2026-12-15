require "test_helper"
require Rails.root.join("db/migrate/20261215130000_drop_project_kind").to_s

# The migration is driven directly (`.new.up`), not through the migrator: the test database is
# loaded from db/schema.rb, so it is already past it. Each test first walks the database back with
# the migration's own `down`, which restores the column, and sets each kind through the migration's
# own Project class, because the app's model no longer knows the column.
#
# THE CLAIM: no page changes. A kind's preset hid panels on every project whose stored layout had no
# `hidden` key, on the public page too, so the preset must be in the row before the column goes.
class DropProjectKindMigrationTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "kinds@example.com", password: "correct horse battery")
    migrate(:down)
  end

  # The transaction's rollback restores the schema but not the column caches, so every test leaves
  # the column gone, as the next test in this process expects.
  teardown do
    migrate(:up) if connection.column_exists?(:projects, :kind)
  end

  test "a laser project with no saved layout keeps the laser preset's hidden set" do
    project = project_of("laser", panels: nil)

    migrate(:up)

    assert_equal({ "hidden" => %w[bom wiring releases sheets] }, project.reload.panels)
  end

  test "a print project's stored views stay beside the hidden set it gains" do
    project = project_of("print", panels: { "views" => { "attachments" => "list" } })

    migrate(:up)

    assert_equal({ "views" => { "attachments" => "list" }, "hidden" => %w[wiring releases sheets] },
                 project.reload.panels)
  end

  test "a laser project whose maker un-hid everything is left as it is" do
    project = project_of("laser", panels: { "hidden" => [] })

    migrate(:up)

    assert_equal({ "hidden" => [] }, project.reload.panels)
  end

  test "an electronics project gains its hidden set and the order that lifts schematics and wiring" do
    project = project_of("electronics", panels: nil)

    migrate(:up)

    panels = project.reload.panels
    assert_equal %w[sheets], panels["hidden"]
    assert_equal %w[readme attachments photos schematics wiring], panels["order"].first(5)
    # The migration's own snapshot of the panels, not Project::PANELS: the row holds the panels as
    # they stood that day, and a key that has since left the page drops out on read.
    assert_equal DropProjectKind::ELECTRONICS_ORDER.sort, panels["order"].sort
  end

  # The preset placed the fixed panels a stored order did not name AFTER it, in the electronics
  # order: wiring ahead of the log and the to-dos. PANELS order would put it behind them.
  test "an electronics project's partial order is completed in the electronics order" do
    project = project_of("electronics", panels: { "order" => %w[tasks attachments], "hidden" => [] })

    migrate(:up)

    assert_equal %w[tasks attachments readme photos schematics wiring models build_log bom releases
                    sheets calculations], project.reload.panels["order"]
    assert_equal [], project.panels["hidden"]
  end

  # THE NO-WRITE BRANCH, on rows the query selects: a layout that already says everything the
  # preset would is not written again.
  test "a project whose layout already holds what the preset would write is not written" do
    stamp = 3.days.ago.change(usec: 0)
    full = %w[readme attachments photos schematics wiring models build_log tasks bom releases sheets calculations]
    laser = project_of("laser", panels: { "hidden" => %w[bom] }, updated_at: stamp)
    board = project_of("electronics", panels: { "hidden" => [], "order" => full.reverse }, updated_at: stamp)

    migrate(:up)

    assert_equal({ "hidden" => %w[bom] }, laser.reload.panels)
    assert_equal stamp, laser.updated_at
    assert_equal full.reverse, board.reload.panels["order"]
    assert_equal stamp, board.updated_at
  end

  test "mixed and other projects are untouched, updated_at included" do
    stamp = 3.days.ago.change(usec: 0)
    mixed = project_of("mixed", panels: nil, updated_at: stamp)
    other = project_of("other", panels: { "order" => %w[tasks] }, updated_at: stamp)

    migrate(:up)

    assert_nil mixed.reload.panels
    assert_equal stamp, mixed.updated_at
    assert_equal({ "order" => %w[tasks] }, other.reload.panels)
    assert_equal stamp, other.updated_at
  end

  # THE PAGE-LEVEL CHECK, through the real model: the maker's page reads `panel_layout`, and the
  # public page, its bundle and its BOM CSV ask Project::Publication#panel_visible?.
  test "after up, a laser project with no saved layout still hides its BOM on the maker's page" do
    project = project_of("laser", panels: nil)

    migrate(:up)

    assert Project.find(project.id).panel_layout.hidden?("bom"), "the maker's page shows the BOM the preset hid"
  end

  test "after up, a laser project with no saved layout still hides its BOM from visitors" do
    project = project_of("laser", panels: nil)

    migrate(:up)

    assert_not Project.find(project.id).publication.panel_visible?("bom"),
               "the public page, bundle and BOM CSV show the BOM the preset hid"
  end

  test "up drops the column and down brings it back with its default" do
    migrate(:up)
    assert_not connection.column_exists?(:projects, :kind)

    migrate(:down)
    assert connection.column_exists?(:projects, :kind, :string, default: "other", null: false)
  end

  private
    def connection = ActiveRecord::Base.connection

    def migrate(direction)
      ActiveRecord::Migration.suppress_messages { DropProjectKind.new.public_send(direction) }
      connection.schema_cache.clear!
      DropProjectKind::Project.reset_column_information
      Project.reset_column_information
    end

    # Created through the app's model (slug, defaults), then given its kind and layout through the
    # migration's own class.
    def project_of(kind, panels:, updated_at: nil)
      project = @user.projects.create!(name: "#{kind.capitalize} #{SecureRandom.hex(2)}")
      row = DropProjectKind::Project.find(project.id)
      row.update_columns({ kind:, panels:, updated_at: }.compact.merge(panels:))
      project
    end
end
