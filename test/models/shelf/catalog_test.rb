require "test_helper"

class ShelvesTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "shv-#{SecureRandom.hex(4)}@example.com",
                         confirmed_at: Time.current, omniauth_signup: true)
  end

  # ROLE_FOLDERS.values.uniq is the seed's folder order and ends in `other` (measured
  # 2026-10-20: cnc laser design models cad code docs images archives pcb other).
  test "a new user gets one shelf per seeded folder, in the seed's order" do
    Shelf::Catalog.ensure!(@user)
    assert_equal Project::Folders::ROLE_FOLDERS.values.uniq,
                 @user.shelves.order(:position).pluck(:name)
  end

  test "other gets a shelf though no rule names it" do
    FilingRule::Lookup.seed!(@user)
    assert_not @user.filing_rules.exists?(folder: "other")
    Shelf::Catalog.ensure!(@user)
    assert @user.shelves.exists?(name: "other")
  end

  test "a folder a rule names gains a shelf, after the seeded ones" do
    Shelf::Catalog.ensure!(@user)
    @user.filing_rules.find_by!(ext: "stl").update!(folder: "prints")
    Shelf::Catalog.ensure!(@user)
    last = @user.shelves.order(:position).last
    assert_equal "prints", last.name
  end

  test "ensure! is idempotent" do
    Shelf::Catalog.ensure!(@user)
    assert_no_difference -> { @user.shelves.count } do
      Shelf::Catalog.ensure!(@user)
    end
  end

  test "by_name answers view and group per folder name and writes nothing" do
    group = @user.shelf_groups.create!(name: "Fabrication", position: 2)
    @user.shelves.create!(name: "laser", default_view: "list", shelf_group: group)
    @user.shelves.create!(name: "docs")
    map = assert_no_difference(-> { @user.shelves.count }) { Shelf::Catalog.by_name(@user) }
    assert_equal Shelf::Catalog::Entry.new(view: "list", group: "Fabrication", group_position: 2), map["laser"]
    assert_equal Shelf::Catalog::Entry.new(view: nil, group: nil, group_position: nil), map["docs"]
  end

  # REMOVING EVERY SHELF BUT `other` IS A CHOICE THAT HOLDS (found in review): with no rules
  # left, FilingRule::Lookup.seed! used to read the user as never seeded and bring every
  # default back on the next read.
  test "a user left with only other is not reseeded" do
    Shelf::Catalog.ensure!(@user)
    @user.shelves.where.not(name: "other").find_each do |shelf|
      @user.filing_rules.where(folder: shelf.name).delete_all
      shelf.destroy!
    end
    Shelf::Catalog.ensure!(@user)
    assert_equal [ "other" ], @user.shelves.pluck(:name)
    assert_equal({}, FilingRule::Lookup.for(@user))
  end

  test "count_for counts what the page will show, without writing" do
    assert_no_difference -> { @user.shelves.count } do
      assert_equal Project::Folders::ROLE_FOLDERS.values.uniq.size, Shelf::Catalog.count_for(@user)
    end
    FilingRule::Lookup.seed!(@user)
    @user.filing_rules.find_by!(ext: "stl").update!(folder: "prints")
    expected = (@user.filing_rules.distinct.pluck(:folder) | [ "other" ]).size
    assert_equal expected, Shelf::Catalog.count_for(@user)
    Shelf::Catalog.ensure!(@user)
    assert_equal @user.shelves.count, Shelf::Catalog.count_for(@user)
  end
end
