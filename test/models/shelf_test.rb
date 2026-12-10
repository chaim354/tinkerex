require "test_helper"

# A SHELF IS A FOLDER INSIDE EVERY PROJECT (2026-10-20), so its name answers the same question
# FilingRule#folder answers, through the SAME check (FilingRule.plain_segment?).
# The model catalog's shelves are Model::Intake::SHELVES and are tested beside it.
class ShelfTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "shelf-#{SecureRandom.hex(4)}@example.com",
                         confirmed_at: Time.current, omniauth_signup: true)
  end

  def other_user!
    User.create!(email: "shelf-o-#{SecureRandom.hex(4)}@example.com",
                 confirmed_at: Time.current, omniauth_signup: true)
  end

  test "the name is normalised the way a filing rule's folder is" do
    assert_equal "laser", @user.shelves.create!(name: " Laser ").name
  end

  test "a reserved name, a slash and a blank are refused" do
    { ".trash" => "isn't allowed", "a/b" => "isn't allowed", "" => "can't be blank" }.each do |bad, msg|
      shelf = @user.shelves.new(name: bad)
      assert_not shelf.valid?, "#{bad.inspect} should be refused"
      assert_includes shelf.errors[:name].join, msg
    end
  end

  test "a name is unique per user, and another user may hold the same one" do
    @user.shelves.create!(name: "laser")
    assert_not @user.shelves.new(name: "Laser").valid?
    assert other_user!.shelves.new(name: "laser").valid?
  end

  test "the default view is automatic or one of the project views" do
    Project::VIEWS.each do |view|
      assert @user.shelves.new(name: "s-#{view}", default_view: view).valid?, view
    end
    automatic = @user.shelves.create!(name: "auto", default_view: "")
    assert_nil automatic.default_view
    grid = @user.shelves.new(name: "grid", default_view: "grid")
    assert_not grid.valid?
    assert_predicate grid.errors[:default_view], :any?
  end

  # §14d: a `*_belongs_to_user` check guarded on presence, safe because ShelfGroup nullifies.
  test "another user's group is refused" do
    theirs = other_user!.shelf_groups.create!(name: "Theirs")
    shelf = @user.shelves.new(name: "laser", shelf_group_id: theirs.id)
    assert_not shelf.valid?
    assert_includes shelf.errors[:shelf_group_id], "isn't one of your groups"

    mine = @user.shelf_groups.create!(name: "Mine")
    assert @user.shelves.new(name: "laser", shelf_group: mine).valid?
  end

  test "only other is the fallback" do
    assert_predicate @user.shelves.new(name: "other"), :fallback?
    assert_not_predicate @user.shelves.new(name: "laser"), :fallback?
  end

  # The house stub helper (sidecars_tasks_test.rb carries the same body; Minitest 6 has no Object#stub).
  def replacing(owner, name, replacement)
    mod = owner.singleton_class
    own = mod.instance_methods(false).include?(name)
    original = mod.instance_method(name)
    mod.define_method(name, &replacement)
    yield
  ensure
    own ? mod.define_method(name, original) : mod.remove_method(name)
  end

  # Both doors are asked of a second account, so the catalog's user can only be the receiver: the
  # account setup made is the first row in the table, and a door that reached for it would pass on
  # @user alone.
  test "User#ensure_default_shelves! runs Shelf::Catalog.ensure! for that user and answers what it answers" do
    later = other_user!
    answer = Object.new
    seen = nil
    replacing(Shelf::Catalog, :ensure!, ->(user) { seen = user; answer }) do
      assert_same answer, later.ensure_default_shelves!
    end
    assert_same later, seen
  end

  test "User#shelf_count answers Shelf::Catalog.count_for for that user" do
    later = other_user!
    seen = nil
    replacing(Shelf::Catalog, :count_for, ->(user) { seen = user; 42 }) do
      assert_equal 42, later.shelf_count
    end
    assert_same later, seen
  end
end
