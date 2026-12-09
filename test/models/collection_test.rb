require "test_helper"

class CollectionTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "coll@example.com")
    @item = @user.items.create!(title: "Knob")
    @collection = @user.collections.create!(name: "Lamp v2 parts")
  end

  test "name is required" do
    assert_not @user.collections.build(name: nil).valid?
  end

  test "adds an item to the collection" do
    @collection.collection_items.create!(user: @user, item: @item)
    assert_equal [ "Knob" ], @collection.reload.items.pluck(:title)
  end

  test "the same item cannot be added twice" do
    @collection.collection_items.create!(user: @user, item: @item)
    dup = @collection.collection_items.build(user: @user, item: @item)
    assert_not dup.valid?
  end

  test "destroying the collection removes memberships but not items" do
    @collection.collection_items.create!(user: @user, item: @item)
    @collection.destroy
    assert Item.exists?(@item.id)
    assert_equal 0, CollectionItem.count
  end

  test "destroying an item removes its collection memberships" do
    @collection.collection_items.create!(user: @user, item: @item)
    assert_difference -> { CollectionItem.count }, -1 do
      @item.destroy
    end
    assert Collection.exists?(@collection.id)
  end
end
