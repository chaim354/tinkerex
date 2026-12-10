require "test_helper"

class StackExclusionTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "unstack-#{SecureRandom.hex(4)}@example.com")
    @file = @user.nodes.create!(node_id: "file-a", name: "box v1.svg", kind: "file")
  end

  test "a pull-out names a live file in its own user's library" do
    assert @user.pull_out_of_stack!(@file.node_id).persisted?

    dir = @user.nodes.create!(node_id: "dir-a", name: "laser", kind: "dir")
    refute @user.stack_exclusions.new(node_id: dir.node_id).valid?, "a folder is in no stack"

    gone = @user.nodes.create!(node_id: "file-gone", name: "box v2.svg", kind: "file", deleted: true)
    refute @user.stack_exclusions.new(node_id: gone.node_id).valid?, "a tombstone is in no stack"

    other = User.create!(email: "other-#{SecureRandom.hex(4)}@example.com")
    other.nodes.create!(node_id: "file-b", name: "theirs.svg", kind: "file")
    assert_raises(ActiveRecord::RecordInvalid) { @user.pull_out_of_stack!("file-b") }
  end

  test "pulling out twice keeps one row, and putting back is idempotent" do
    first = @user.pull_out_of_stack!(@file.node_id)
    assert_equal first, @user.pull_out_of_stack!(@file.node_id)
    assert_equal 1, @user.stack_exclusions.count

    assert @user.put_back_in_stack!(@file.node_id)
    refute @user.put_back_in_stack!(@file.node_id)
    assert_equal 0, @user.stack_exclusions.count
  end

  test "putting back touches only this user's pull-out" do
    other = User.create!(email: "other-#{SecureRandom.hex(4)}@example.com")
    other.nodes.create!(node_id: @file.node_id, name: "theirs.svg", kind: "file")
    other.pull_out_of_stack!(@file.node_id)
    @user.pull_out_of_stack!(@file.node_id)

    @user.put_back_in_stack!(@file.node_id)
    assert_equal 1, other.stack_exclusions.count
  end

  # node_id is unique per user, not across the table, so another account can already hold a
  # pull-out under this file's id. Answering that row would leave this user's file in its stack
  # while reporting it pulled out.
  test "pulling out makes this user's own row, whatever another user holds under the same id" do
    other = User.create!(email: "other-#{SecureRandom.hex(4)}@example.com")
    other.nodes.create!(node_id: @file.node_id, name: "theirs.svg", kind: "file")
    theirs = other.pull_out_of_stack!(@file.node_id)

    mine = @user.pull_out_of_stack!(@file.node_id)

    refute_equal theirs, mine
    assert_equal @user, mine.user
    assert_equal [ 1, 1 ], [ @user.stack_exclusions.count, other.stack_exclusions.count ]
  end

  # ONE FILE PER CALL, taken by its string form. ActiveRecord reads an Array as IN (...), so a list
  # handed through as it came would answer the row of a file already out instead of refusing, and a
  # put-back would remove every row the list names.
  test "a list of ids names no file: nothing is answered for it and nothing is removed" do
    @user.pull_out_of_stack!(@file.node_id)

    assert_raises(ActiveRecord::RecordInvalid) { @user.pull_out_of_stack!([ @file.node_id ]) }
    refute @user.put_back_in_stack!([ @file.node_id ])
    assert_equal [ @file.node_id ], @user.stack_exclusions.pluck(:node_id)
  end
end
