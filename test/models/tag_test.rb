require "test_helper"

class TagTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "tag@example.com")
    @item = @user.items.create!(title: "Gear")
  end

  test "tag name is unique per user" do
    @user.tags.create!(name: "printed")
    dup = @user.tags.build(name: "printed")
    assert_not dup.valid?
  end

  test "same name allowed for a different user" do
    @user.tags.create!(name: "printed")
    other = User.create!(email: "o@example.com")
    assert other.tags.build(name: "printed").valid?
  end

  test "tagging links a tag to an item" do
    tag = @user.tags.create!(name: "useful")
    @item.taggings.create!(user: @user, tag: tag)
    assert_equal [ "useful" ], @item.reload.tags.pluck(:name)
  end

  test "destroying a tag removes its taggings" do
    tag = @user.tags.create!(name: "useful")
    @item.taggings.create!(user: @user, tag: tag)
    assert_difference -> { Tagging.count }, -1 do
      tag.destroy
    end
  end
end
