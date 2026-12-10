require "test_helper"

# User's four model-catalog and filing-rule methods. Each only reaches its nested object, whose own
# test is the rule: Model::Intake (test/models/model/intake_test.rb), Model::Intake::Prune
# (intake_prune_test.rb), Model::Folder (folder_test.rb) and FilingRule::Lookup
# (test/models/filing_rule/lookup_test.rb).
class UserModelCatalogTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "user-catalog-#{SecureRandom.hex(4)}@example.com")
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

  test "catalogue_models runs Model::Intake.for_user for this user and answers its RunResult" do
    answer = Object.new
    seen = []
    replacing(Model::Intake, :for_user, ->(**kw) { seen << kw; answer }) do
      assert_same answer, @user.catalogue_models
      assert_same answer, @user.catalogue_models(cap: 5)
    end
    assert_equal [ { user: @user, cap: nil }, { user: @user, cap: 5 } ], seen
  end

  test "prune_models runs Model::Intake::Prune.for_user dry unless told to apply" do
    answer = Object.new
    seen = []
    replacing(Model::Intake::Prune, :for_user, ->(**kw) { seen << kw; answer }) do
      assert_same answer, @user.prune_models
      assert_same answer, @user.prune_models(apply: true)
    end
    assert_equal [ { user: @user, apply: false }, { user: @user, apply: true } ], seen
  end

  test "model_shown_in_folder asks Model::Folder.model_in about this user's folder and answers it" do
    answer = Object.new
    seen = nil
    replacing(Model::Folder, :model_in, ->(user, folder) { seen = [ user, folder ]; answer }) do
      assert_same answer, @user.model_shown_in_folder("d-folder")
    end
    assert_equal [ @user, "d-folder" ], seen
  end

  test "filing_rule_lookup answers FilingRule::Lookup.for this user, read afresh each time" do
    seen = []
    replacing(FilingRule::Lookup, :for, ->(user) { seen << user; { "stl" => "models" } }) do
      assert_equal({ "stl" => "models" }, @user.filing_rule_lookup)
      @user.filing_rule_lookup
    end
    assert_equal [ @user, @user ], seen, "not memoised: the old call site read it once per call"
  end
end
