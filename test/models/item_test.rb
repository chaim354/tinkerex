require "test_helper"

class ItemTest < ActiveSupport::TestCase
  setup { @user = User.create!(email: "item@example.com") }

  test "valid with a title" do
    item = @user.items.build(title: "Benchy")
    assert item.valid?
  end

  test "title is required" do
    item = @user.items.build(title: nil)
    assert_not item.valid?
    assert_includes item.errors[:title], "can't be blank"
  end

  test "item_type must be in the allowed set" do
    item = @user.items.build(title: "x", item_type: "bogus")
    assert_not item.valid?
  end

  test "defaults item_type to other and origin to downloaded" do
    item = @user.items.create!(title: "x")
    assert_equal "other", item.item_type
    assert_equal "downloaded", item.origin
  end

  test "scoped to the user via the association" do
    @user.items.create!(title: "mine")
    other = User.create!(email: "other@example.com")
    other.items.create!(title: "theirs")
    assert_equal [ "mine" ], @user.items.pluck(:title)
  end

  test "of_type filters by type when given" do
    @user.items.create!(title: "a", item_type: "model_3d")
    @user.items.create!(title: "b", item_type: "cad")
    assert_equal [ "a" ], @user.items.of_type("model_3d").pluck(:title)
  end

  test "of_type returns all when type is blank" do
    @user.items.create!(title: "a", item_type: "model_3d")
    @user.items.create!(title: "b", item_type: "cad")
    assert_equal 2, @user.items.of_type(nil).count
  end

  test "origin must be in the allowed set" do
    item = @user.items.build(title: "x", origin: "pirated")
    assert_not item.valid?
  end
end
