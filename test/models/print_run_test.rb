require "test_helper"

class PrintRunTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "pr-#{SecureRandom.hex(4)}@example.com")
    @model = @user.models.create!(title: "Dragon")
  end

  test "requires outcome in the allowed set" do
    assert_not @model.print_runs.build(printed_on: Date.today, outcome: "meh").valid?
    assert @model.print_runs.build(printed_on: Date.today, outcome: "success").valid?
  end

  test "a success run flips the model to printed" do
    @model.print_runs.create!(printed_on: Date.today, outcome: "success", printer: "MK4")
    assert_equal "printed", @model.reload.print_status
  end

  test "a failed run flips the model to failed" do
    @model.print_runs.create!(printed_on: Date.today, outcome: "failed")
    assert_equal "failed", @model.reload.print_status
  end

  test "the most recent run wins" do
    @model.print_runs.create!(printed_on: Date.new(2026, 7, 20), outcome: "failed")
    @model.print_runs.create!(printed_on: Date.new(2026, 7, 22), outcome: "success")
    assert_equal "printed", @model.reload.print_status
  end

  test "destroying the latest run recomputes from what remains" do
    @model.print_runs.create!(printed_on: Date.new(2026, 7, 20), outcome: "success")
    latest = @model.print_runs.create!(printed_on: Date.new(2026, 7, 22), outcome: "failed")
    assert_equal "failed", @model.reload.print_status
    latest.destroy!
    assert_equal "printed", @model.reload.print_status
  end

  test "removing the last run leaves the status untouched" do
    @model.update!(print_status: "want_to_print")
    run = @model.print_runs.create!(printed_on: Date.today, outcome: "success")
    assert_equal "printed", @model.reload.print_status
    run.destroy!
    assert_equal "printed", @model.reload.print_status # NOT reset to want_to_print
  end

  test "destroying the model destroys its print runs" do
    @model.print_runs.create!(printed_on: Date.today, outcome: "success")
    assert_difference "PrintRun.count", -1 do
      @model.destroy
    end
  end

  test "tie on printed_on breaks by id (later-created wins)" do
    @model.print_runs.create!(printed_on: Date.today, outcome: "failed")
    @model.print_runs.create!(printed_on: Date.today, outcome: "success")
    assert_equal "printed", @model.reload.print_status
  end

  test "backfilling an older run after a newer one does not change status" do
    @model.print_runs.create!(printed_on: Date.new(2026, 7, 22), outcome: "success")
    @model.print_runs.create!(printed_on: Date.new(2026, 7, 20), outcome: "failed")
    assert_equal "printed", @model.reload.print_status
  end

  # --- User#print_run_choices: the "Log a print" datalists --------------------------------------

  # Across every model of the user's, each name once, and a run logged with no printer or no
  # material offers nothing. Sorted here: the order is the database's.
  test "print_run_choices offers each printer and material the user has logged, once, and no blank" do
    benchy = @user.models.create!(title: "Benchy")
    @model.print_runs.create!(printed_on: Date.today, outcome: "success", printer: "MK4", material: "PLA")
    @model.print_runs.create!(printed_on: Date.today, outcome: "failed", printer: "MK4", material: "PETG")
    benchy.print_runs.create!(printed_on: Date.today, outcome: "success", printer: "Voron", material: "")
    @model.print_runs.create!(printed_on: Date.today, outcome: "success")

    printers, materials = @user.print_run_choices

    assert_equal %w[MK4 Voron], printers.sort
    assert_equal %w[PETG PLA], materials.sort
  end

  # The datalists are the user's own vocabulary. Another account's printer and material names are
  # theirs, and offering them here would disclose what someone else owns and prints with.
  test "print_run_choices never offers what another user logged" do
    other = User.create!(email: "pr-other-#{SecureRandom.hex(4)}@example.com")
    other.models.create!(title: "Theirs").print_runs.create!(printed_on: Date.today, outcome: "success",
                                                             printer: "Their Bambu", material: "Their ABS")
    @model.print_runs.create!(printed_on: Date.today, outcome: "success", printer: "MK4", material: "PLA")

    assert_equal [ %w[MK4], %w[PLA] ], @user.print_run_choices
    assert_equal [ [ "Their Bambu" ], [ "Their ABS" ] ], other.print_run_choices
  end

  # The suite runs on SQLite, which accepts a SELECT DISTINCT ordered by a column outside its
  # select list; Postgres raises on it. So the statement is asserted, not its result.
  test "print_run_choices issues no ordered SELECT DISTINCT, which Postgres would refuse" do
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      statements << payload[:sql] if payload[:sql].include?("DISTINCT")
    end
    begin
      @user.print_run_choices
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    assert_equal 2, statements.size, "expected the two datalist queries, got: #{statements.inspect}"
    statements.each { |sql| assert_no_match(/ORDER BY/i, sql) }
  end
end
