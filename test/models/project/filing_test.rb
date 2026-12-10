require "test_helper"

# Project::Filing is delegation and one check. Each method must reach its nested object with this
# project (and so this project's owner) and the caller's arguments, and answer exactly what that
# object answered; and each method that is handed a second record must refuse one that is not the
# owner's. The objects' own behaviour is pinned by their own suites (attacher_test, intake_test, ...).
class ProjectFilingTest < ActiveSupport::TestCase
  ANSWER = Object.new

  setup do
    # Created first on purpose: the owner must not be the first user row, or an object that acted
    # as `User.first` instead of the project's owner would pass every test here.
    @other = User.create!(email: "filing-other@example.com")
    @user = User.create!(email: "filing@example.com")
    @project = @user.projects.create!(name: "Desk Lamp")
    # A stand-in for a node (or a model) of the owner's: the delegation tests stub the nested
    # object, so all Project::Filing itself reads off it is whose it is.
    @node = Struct.new(:node_id, :name, :user_id).new("n-1", "x.svg", @user.id)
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

  test "save_with_folder calls Project::Creation.save with this project" do
    seen = nil
    replacing(Project::Creation, :save, ->(*args) { seen = args; ANSWER }) do
      assert_same ANSWER, @project.save_with_folder
    end
    assert_equal [ @project ], seen
  end

  test "attach calls Project::Attacher#call for this project and its owner" do
    seen = {}
    replacing_attacher(:call, seen, ANSWER) do
      assert_same ANSWER, @project.attach(@node)
    end
    assert_equal({ user: @user, project: @project, args: [ @node ], kw: {} }, seen)
  end

  test "attach_model calls Project::Attacher#attach_model" do
    seen = {}
    model = Struct.new(:user_id).new(@user.id)
    replacing_attacher(:attach_model, seen, ANSWER) do
      assert_same ANSWER, @project.attach_model(model)
    end
    assert_equal({ user: @user, project: @project, args: [ model ], kw: {} }, seen)
  end

  test "relocate calls Project::Attacher#relocate with the new name" do
    seen = {}
    replacing_attacher(:relocate, seen, ANSWER) do
      assert_same ANSWER, @project.relocate(@node, new_name: "y.svg")
    end
    assert_equal({ user: @user, project: @project, args: [ @node ], kw: { new_name: "y.svg" } }, seen)
  end

  test "relocation_refusal_for calls Project::Attacher#refusal_for with no within_own_folder" do
    seen = {}
    replacing_attacher(:refusal_for, seen, ANSWER) do
      assert_same ANSWER, @project.relocation_refusal_for(@node)
    end
    assert_equal({ user: @user, project: @project, args: [ @node ], kw: {} }, seen)
  end

  test "model_owning calls Project::Attacher#model_owning" do
    seen = {}
    replacing_attacher(:model_owning, seen, ANSWER) do
      assert_same ANSWER, @project.model_owning(@node)
    end
    assert_equal({ user: @user, project: @project, args: [ @node ], kw: {} }, seen)
  end

  test "attach_picker_rows calls Project::AttachPicker.rows with this project" do
    seen = nil
    nodes = [ @node ]
    replacing(Project::AttachPicker, :rows, ->(**kw) { seen = kw; ANSWER }) do
      assert_same ANSWER, @project.attach_picker_rows(nodes)
    end
    assert_equal({ project: @project, nodes: }, seen)
  end

  test "intake calls Project::Intake.for_project with this project, passing dry_run and move through" do
    seen = nil
    replacing(Project::Intake, :for_project, ->(*args, **kw) { seen = [ args, kw ]; ANSWER }) do
      assert_same ANSWER, @project.intake(dry_run: true, move: false)
    end
    assert_equal [ [ @project ], { dry_run: true, move: false } ], seen
  end

  test "folder_listing builds a Project::FolderListing for the owner and this project" do
    seen = nil
    replacing(Project::FolderListing, :new, ->(*args, **kw) { seen = [ args, kw ]; ANSWER }) do
      assert_same ANSWER, @project.folder_listing(file_cap: 7)
    end
    assert_equal [ [ @user, @project ], { file_cap: 7 } ], seen
  end

  # EVERY METHOD ACTS AS THE PROJECT'S OWNER, AND NONE TAKES A USER TO SAY OTHERWISE. Each method
  # builds its own nested object, so each is asked; the list is checked against the concern's own
  # public methods so a new one cannot be missed.
  FILING_METHODS = %i[save_with_folder attach attach_model relocate relocation_refusal_for
                      model_owning attach_picker_rows intake folder_listing].freeze

  # The user `method`'s nested object acts as: read off the object's stub where it holds one, and
  # off the project it was handed where the project is all it takes.
  def owner_reaching(method)
    seen = nil
    case method
    when :save_with_folder
      replacing(Project::Creation, :save, ->(project) { seen = project.user; ANSWER }) { @project.save_with_folder }
    when :attach_picker_rows
      replacing(Project::AttachPicker, :rows, ->(project:, **) { seen = project.user; ANSWER }) { @project.attach_picker_rows([ @node ]) }
    when :intake
      replacing(Project::Intake, :for_project, ->(project, **) { seen = project.user; ANSWER }) { @project.intake }
    when :folder_listing
      replacing(Project::FolderListing, :new, ->(user, _project, **) { seen = user; ANSWER }) { @project.folder_listing }
    else
      hold = {}
      on_attacher = { attach: :call, relocation_refusal_for: :refusal_for }.fetch(method, method)
      replacing_attacher(on_attacher, hold, ANSWER) { @project.public_send(method, @node) }
      seen = hold[:user]
    end
    seen
  end

  test "FILING_METHODS is every instance method Project::Filing defines" do
    assert_equal FILING_METHODS.sort, Project::Filing.public_instance_methods(false).sort
  end

  test "every method acts as the project's owner, read off the project" do
    @project = Project.find(@project.id) # a fresh row: the owner must come off the project, not a local
    assert_equal FILING_METHODS.index_with { @user.id },
                 FILING_METHODS.index_with { |m| owner_reaching(m)&.id }
  end

  # --- the second record must be the owner's -------------------------------------------------------
  #
  # The nested objects scope their lookups to the project's owner, so each refuses a node or model
  # of another user's before it looks anything up (Project::Attacher#same_owner!, and the same
  # comparison in Project::AttachPicker.rows). Asked here through the project's own methods, the
  # way every caller outside app/models reaches them. Real rows, and rows only: the refusal
  # comes before anything reaches the port, so these run alike on every backend. `writes_nothing`
  # is what makes a missing check fail loudly rather than attach, move or mint a folder.

  def their_node(**attrs) = @other.nodes.create!(node_id: "n-theirs", name: "theirs.svg", kind: "file", **attrs)

  def writes_nothing(node, &block)
    assert_no_difference -> { FileAttachment.count } do
      assert_no_changes -> { [ node.reload.parent_node_id, node.name, Node.count, @project.reload.folder_node_id ] }, &block
    end
  end

  test "attach refuses another user's node and writes nothing" do
    node = their_node
    writes_nothing(node) { assert_raises(FileLayer::NotFound) { @project.attach(node) } }
  end

  test "attach_model refuses another user's model and writes nothing" do
    node = their_node
    model = @other.models.create!(title: "Theirs")
    model.file_attachments.create!(user: @other, node_id: node.node_id, role: "model")
    writes_nothing(node) { assert_raises(FileLayer::NotFound) { @project.attach_model(model) } }
  end

  # The attachment is written past the app's own writers, which would refuse a node that is not in
  # the owner's library: with it in place the only thing between the foreign node and a move into
  # this project's folder is the owner check.
  test "relocate refuses another user's node and moves nothing" do
    node = their_node
    FileAttachment.insert_all([ { user_id: @user.id, attachable_type: "Project", attachable_id: @project.id,
                                  node_id: node.node_id, role: "vector" } ])
    writes_nothing(node) { assert_raises(FileLayer::NotFound) { @project.relocate(node) } }
  end

  test "relocation_refusal_for refuses another user's node instead of answering that nothing forbids the move" do
    node = their_node
    writes_nothing(node) { assert_raises(FileLayer::NotFound) { @project.relocation_refusal_for(node) } }
  end

  test "model_owning refuses another user's node" do
    node = their_node
    writes_nothing(node) { assert_raises(FileLayer::NotFound) { @project.model_owning(node) } }
  end

  test "attach_picker_rows refuses a list holding another user's node" do
    mine = @user.nodes.create!(node_id: "n-mine", name: "mine.svg", kind: "file")
    node = their_node
    writes_nothing(node) { assert_raises(FileLayer::NotFound) { @project.attach_picker_rows([ mine, node ]) } }
  end

  # THE CHECK READS THE OWNER, NOT THE ROW ID. A foreign node whose row id happens to equal the
  # project's is still refused, and the owner's own node, whose row id is not the project's, is
  # still answered: a check comparing `id` gets both of these backwards.
  test "the owner check compares owners, never row ids" do
    theirs = their_node(id: @project.id)
    mine = @user.nodes.create!(node_id: "n-mine", name: "mine.svg", kind: "file")
    assert_not_equal @project.id, mine.id, "the fixture: the owner's node must not share the project's row id"

    assert_raises(FileLayer::NotFound) { @project.model_owning(theirs) }
    assert_nil @project.model_owning(mine)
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
