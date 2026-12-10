require "test_helper"

# User::ProjectFiling is delegation, with one exception: each method must reach its nested Project
# object with this user and the caller's arguments, and answer exactly what that object answered.
# The exception is #available_project_slug, which holds its own rule and is tested as one below.
class UserProjectFilingTest < ActiveSupport::TestCase
  ANSWER = Object.new

  setup do
    @user = User.create!(email: "user-filing@example.com")
  end

  def replacing(owner, name, replacement)
    mod = owner.singleton_class
    own = mod.instance_methods(false).include?(name)
    original = mod.instance_method(name)
    mod.define_method(name, &replacement)
    yield
  ensure
    own ? mod.define_method(name, original) : mod.remove_method(name)
  end

  test "discover_projects calls Project::Discovery.for_user with the cap" do
    seen = nil
    replacing(Project::Discovery, :for_user, ->(**kw) { seen = kw; ANSWER }) do
      assert_same ANSWER, @user.discover_projects(cap: 3)
    end
    assert_equal({ user: @user, cap: 3 }, seen)
  end

  test "intake_projects calls Project::Intake.for_user with dry_run and cap" do
    seen = nil
    replacing(Project::Intake, :for_user, ->(**kw) { seen = kw; ANSWER }) do
      assert_same ANSWER, @user.intake_projects(dry_run: true, cap: 9)
    end
    assert_equal({ user: @user, dry_run: true, cap: 9 }, seen)
  end

  # The node alone: Project::Intake.for_node acts as the node's own user.
  test "intake_project_owning calls Project::Intake.for_node with this user's node" do
    seen = nil
    node = Node.new(user_id: @user.id)
    replacing(Project::Intake, :for_node, ->(*args, **kw) { seen = [ args, kw ]; ANSWER }) do
      assert_same ANSWER, @user.intake_project_owning(node)
    end
    assert_equal [ [ node ], {} ], seen
  end

  test "intake_project_owning answers nil for another user's node and sweeps nothing" do
    node = Node.new(user_id: @user.id + 1)
    replacing(Project::Intake, :for_node, ->(*) { flunk "ran a sweep for a node that is not this user's" }) do
      assert_nil @user.intake_project_owning(node)
    end
  end

  test "filing_destination_for calls Project::Intake.destination_for" do
    seen = nil
    replacing(Project::Intake, :destination_for, ->(**kw) { seen = kw; ANSWER }) do
      assert_same ANSWER, @user.filing_destination_for(parent_node_id: "d-1", name: "x.svg")
    end
    assert_equal({ user: @user, parent_node_id: "d-1", name: "x.svg" }, seen)
  end

  test "model_owners_by_node calls Project::Attacher.owners_by_node" do
    seen = nil
    replacing(Project::Attacher, :owners_by_node, ->(*args) { seen = args; ANSWER }) do
      assert_same ANSWER, @user.model_owners_by_node(%w[n-1 n-2])
    end
    assert_equal [ @user, %w[n-1 n-2] ], seen
  end

  test "projects_by_folder calls Project::Groups.claims" do
    seen = nil
    replacing(Project::Groups, :claims, ->(user) { seen = user; ANSWER }) do
      assert_same ANSWER, @user.projects_by_folder
    end
    assert_same @user, seen
  end

  # --- available_project_slug: the one method here with a rule of its own -------------------------

  test "available_project_slug de-dups against the user's existing projects" do
    @user.projects.create!(name: "Desk Lamp")

    assert_equal "desk-lamp-2", @user.available_project_slug(from: "Desk Lamp")
  end

  # ANY PURELY NON-LATIN NAME REDUCES TO "" — slugify keeps only [a-z0-9] — and
  # `validates :slug, presence: true` would then raise inside a recurring job. Not exotic:
  # プロジェクト, Проект, 模型.
  test "available_project_slug falls back to project for a name with no latin characters" do
    assert_equal "project", @user.available_project_slug(from: "プロジェクト")
  end
end
