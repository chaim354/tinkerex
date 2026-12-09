require "test_helper"

# Project::Filing is delegation and nothing else: each method must reach its nested object with the
# acting user, this project and the caller's arguments, and answer exactly what that object answered.
# The objects' own behaviour is pinned by their own suites (attacher_test, intake_test, ...).
class ProjectFilingTest < ActiveSupport::TestCase
  ANSWER = Object.new

  setup do
    @user = User.create!(email: "filing@example.com")
    @project = @user.projects.create!(name: "Desk Lamp")
    @node = Struct.new(:node_id, :name).new("n-1", "x.svg")
  end

  # A class method, replaced on the singleton (the house helper's body).
  def replacing(owner, name, replacement)
    mod = owner.singleton_class
    own = mod.instance_methods(false).include?(name)
    original = mod.instance_method(name)
    mod.define_method(name, &replacement)
    yield
  ensure
    own ? mod.define_method(name, original) : mod.remove_method(name)
  end

  # An instance method of Project::Attacher, replaced on the class; `seen` gets the receiver's
  # user and project, so a test can tell which attacher was built.
  def replacing_attacher(name, seen, answer)
    original = Project::Attacher.instance_method(name)
    Project::Attacher.define_method(name) do |*args, **kw|
      seen.merge!(user: @user, project: @project, args:, kw:)
      answer
    end
    yield
  ensure
    Project::Attacher.define_method(name, original)
  end

  test "save_with_folder calls Project::Creation with the user and this project" do
    seen = nil
    replacing(Project::Creation, :call, ->(*args) { seen = args; ANSWER }) do
      assert_same ANSWER, @project.save_with_folder(user: @user)
    end
    assert_equal [ @user, @project ], seen
  end

  test "attach calls Project::Attacher#call for this project and user" do
    seen = {}
    replacing_attacher(:call, seen, ANSWER) do
      assert_same ANSWER, @project.attach(@node, user: @user)
    end
    assert_equal({ user: @user, project: @project, args: [ @node ], kw: {} }, seen)
  end

  test "attach_model calls Project::Attacher#attach_model" do
    seen = {}
    model = Object.new
    replacing_attacher(:attach_model, seen, ANSWER) do
      assert_same ANSWER, @project.attach_model(model, user: @user)
    end
    assert_equal({ user: @user, project: @project, args: [ model ], kw: {} }, seen)
  end

  test "relocate calls Project::Attacher#relocate with the new name" do
    seen = {}
    replacing_attacher(:relocate, seen, ANSWER) do
      assert_same ANSWER, @project.relocate(@node, user: @user, new_name: "y.svg")
    end
    assert_equal({ user: @user, project: @project, args: [ @node ], kw: { new_name: "y.svg" } }, seen)
  end

  test "relocation_refusal_for calls Project::Attacher#refusal_for with no within_own_folder" do
    seen = {}
    replacing_attacher(:refusal_for, seen, ANSWER) do
      assert_same ANSWER, @project.relocation_refusal_for(@node, user: @user)
    end
    assert_equal({ user: @user, project: @project, args: [ @node ], kw: {} }, seen)
  end

  test "model_owning calls Project::Attacher#model_owning" do
    seen = {}
    replacing_attacher(:model_owning, seen, ANSWER) do
      assert_same ANSWER, @project.model_owning(@node, user: @user)
    end
    assert_equal({ user: @user, project: @project, args: [ @node ], kw: {} }, seen)
  end

  test "attach_picker_rows calls Project::AttachPicker.rows" do
    seen = nil
    nodes = [ @node ]
    replacing(Project::AttachPicker, :rows, ->(**kw) { seen = kw; ANSWER }) do
      assert_same ANSWER, @project.attach_picker_rows(nodes, user: @user)
    end
    assert_equal({ user: @user, project: @project, nodes: }, seen)
  end

  test "intake calls Project::Intake.for_project, passing dry_run and move through" do
    seen = nil
    replacing(Project::Intake, :for_project, ->(**kw) { seen = kw; ANSWER }) do
      assert_same ANSWER, @project.intake(user: @user, dry_run: true, move: false)
    end
    assert_equal({ user: @user, project: @project, dry_run: true, move: false }, seen)
  end

  test "folder_listing builds a Project::FolderListing for the user and this project" do
    seen = nil
    replacing(Project::FolderListing, :new, ->(*args, **kw) { seen = [ args, kw ]; ANSWER }) do
      assert_same ANSWER, @project.folder_listing(user: @user, file_cap: 7)
    end
    assert_equal [ [ @user, @project ], { file_cap: 7 } ], seen
  end

  # `user:` DEFAULTS TO THE PROJECT'S OWNER ON EVERY METHOD, AND AN EXPLICIT ONE STILL WINS. Each
  # method spells its own default, so each is asked; the list is checked against the concern's own
  # public methods so a new one cannot be missed.
  FILING_METHODS = %i[save_with_folder attach attach_model relocate relocation_refusal_for
                      model_owning attach_picker_rows intake folder_listing].freeze

  # The user `method` hands its nested object, read off that object's stub.
  def user_reaching(method, **kw)
    seen = nil
    record = ->(user) { seen = user; ANSWER }
    case method
    when :save_with_folder
      replacing(Project::Creation, :call, ->(user, _project) { record.(user) }) { @project.save_with_folder(**kw) }
    when :attach_picker_rows
      replacing(Project::AttachPicker, :rows, ->(user:, **) { record.(user) }) { @project.attach_picker_rows([ @node ], **kw) }
    when :intake
      replacing(Project::Intake, :for_project, ->(user:, **) { record.(user) }) { @project.intake(**kw) }
    when :folder_listing
      replacing(Project::FolderListing, :new, ->(user, _project, **) { record.(user) }) { @project.folder_listing(**kw) }
    else
      hold = {}
      on_attacher = { attach: :call, relocation_refusal_for: :refusal_for }.fetch(method, method)
      replacing_attacher(on_attacher, hold, ANSWER) { @project.public_send(method, @node, **kw) }
      seen = hold[:user]
    end
    seen
  end

  test "FILING_METHODS is every instance method Project::Filing defines" do
    assert_equal FILING_METHODS.sort, Project::Filing.public_instance_methods(false).sort
  end

  test "with no user: every method acts as the project's owner" do
    @project = Project.find(@project.id) # a fresh row: the default must read the owner, not a local
    assert_equal FILING_METHODS.index_with { @user.id },
                 FILING_METHODS.index_with { |m| user_reaching(m)&.id }
  end

  test "an explicit user: still wins over the project's owner" do
    other = User.create!(email: "filing-other@example.com")
    assert_equal FILING_METHODS.index_with { other.id },
                 FILING_METHODS.index_with { |m| user_reaching(m, user: other)&.id }
  end

  test "Project.adoptable_name? asks Project::Discovery.adoptable_name?" do
    seen = nil
    replacing(Project::Discovery, :adoptable_name?, ->(name) { seen = name; ANSWER }) do
      assert_same ANSWER, Project.adoptable_name?("Desk Lamp")
    end
    assert_equal "Desk Lamp", seen
  end

  test "Project.group_by_folder calls Project::Groups.by_folder with the block" do
    seen = nil
    replacing(Project::Groups, :by_folder, ->(items, **kw, &blk) { seen = [ items, kw, blk.call(:item) ]; ANSWER }) do
      assert_same ANSWER, Project.group_by_folder([ :item ], projects: {}, tree: :tree, order: :listed) { |i| "dir-of-#{i}" }
    end
    assert_equal [ [ :item ], { projects: {}, tree: :tree, order: :listed }, "dir-of-item" ], seen
  end
end
