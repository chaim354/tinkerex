require "test_helper"

# AddonFile's own methods. Its origin lookup is AddonFile::Origin, tested in addon_file/origin_test.rb;
# these only prove the two class methods reach it.
class AddonFileTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "addon-file-#{SecureRandom.hex(4)}@example.com")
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

  test "origins_for asks AddonFile::Origin.for about those nodes and answers its hash" do
    answer = { "n" => :state }
    seen = nil
    replacing(AddonFile::Origin, :for, ->(**kw) { seen = kw; answer }) do
      assert_same answer, AddonFile.origins_for(user: @user, node_ids: %w[n m])
    end
    assert_equal({ user: @user, node_ids: %w[n m] }, seen)
  end

  test "origin_link_for asks AddonFile::Origin.link_for about that state and answers its link" do
    answer = { url: "/tools/x", title: "X" }
    seen = nil
    replacing(AddonFile::Origin, :link_for, ->(state, **kw) { seen = [ state, kw ]; answer }) do
      assert_same answer, AddonFile.origin_link_for(:state, addons: [ :a ])
    end
    assert_equal [ :state, { addons: [ :a ] } ], seen
  end
end
