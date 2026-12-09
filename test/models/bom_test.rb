require "test_helper"

class BomTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "bom@example.com")
    @project = @user.projects.create!(name: "Lamp")
  end

  test "valid belonging to a project" do
    bom = @project.boms.build(user: @user)
    assert bom.valid?
  end

  test "defaults name to BOM and revision to 1" do
    bom = @project.boms.create!(user: @user)
    assert_equal "BOM", bom.name
    assert_equal 1, bom.revision
  end

  test "revision must be positive" do
    bom = @project.boms.build(user: @user, revision: 0)
    assert_not bom.valid?
  end

  test "the project must belong to the same user" do
    other = User.create!(email: "o@example.com")
    foreign = other.projects.create!(name: "Theirs")
    bom = Bom.new(user: @user, project_id: foreign.id)
    assert_not bom.valid?
    assert_includes bom.errors[:project_id], "must reference your own project"
  end

  test "a project can have many revisions" do
    @project.boms.create!(user: @user, revision: 1)
    @project.boms.create!(user: @user, revision: 2)
    assert_equal [ 1, 2 ], @project.boms.order(:revision).pluck(:revision)
  end

  test "destroying the project destroys its boms" do
    @project.boms.create!(user: @user)
    assert_difference -> { Bom.count }, -1 do
      @project.destroy
    end
  end

  # Bom#rollup is Bom::Rollup over the lines the caller loaded, never a second read of `lines`.
  test "rollup totals exactly the lines it is handed" do
    bom = @project.boms.create!(user: @user)
    bom.lines.create!(user: @user, part_name: "22 AWG wire", quantity: 1)
    loaded = bom.lines.includes(:inventory_item, :supplier).to_a

    rollup = bom.rollup(loaded)

    assert_instance_of Bom::Rollup, rollup
    assert_same loaded, rollup.lines
    assert_equal 0, bom.rollup([]).count, "the totals are over the lines handed in, not the association"
  end
end
