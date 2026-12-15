require "test_helper"

# Project::Page hands this project to the nested object that does the work (and its owner, where
# the object is not built from a project) and returns that object's answer unchanged. Each test
# replaces the object's entry point for its block and asserts what reached it and what came back.
class Project::PageTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "page@example.com")
    @project = @user.projects.create!(name: "Lamp", kind: "laser", description: "A lamp.", cover_node_id: "n-cover")
    @answer = Object.new
  end

  test "publication is a fresh Project::Publication of this project on every call" do
    pub = @project.publication

    assert_instance_of Project::Publication, pub
    assert_same @project, pub.project
    refute_same pub, @project.publication, "the page object memoises its reads; the accessor must not hold one"
  end

  test "release! builds the snapshot from this project, takes it with the arguments, and returns its result" do
    seen = {}
    answer = @answer # a local: define_method runs the lambda with the stubbed class as self
    snapshot = Object.new
    snapshot.define_singleton_method(:take) { |**kw| seen[:take] = kw; answer }
    replacing(Release::Snapshot, :new, ->(*args, **kw) { seen[:new] = [ args, kw ]; snapshot }) do
      assert_same @answer, @project.release!(version: "v1", notes: "n", git_tag: "t", repo_node_id: "r")
    end

    assert_equal({ new: [ [ @project ], {} ],
                   take: { version: "v1", notes: "n", git_tag: "t", repo_node_id: "r" } }, seen)
  end

  test "release_tags asks Release::Tags with the owner, the listing and the capabilities" do
    seen = nil
    answer = @answer # a local: define_method runs the lambda with the stubbed class as self
    replacing(Release::Tags, :for, ->(**kw) { seen = kw; answer }) do
      assert_same @answer, @project.release_tags(listing: :listing, capabilities: :caps)
    end

    assert_equal({ user: @user, listing: :listing, capabilities: :caps }, seen)
  end

  test "hidden_rows asks Project::HiddenRows about this project" do
    seen = nil
    answer = @answer # a local: define_method runs the lambda with the stubbed class as self
    replacing(Project::HiddenRows, :for, ->(**kw) { seen = kw; answer }) do
      assert_same @answer, @project.hidden_rows(layout: :layout, sheets: :sheets)
    end

    assert_equal({ project: @project, layout: :layout, sheets: :sheets }, seen)
  end

  test "models_panel asks Project::Models with this project and the attached ids" do
    seen = nil
    answer = @answer # a local: define_method runs the lambda with the stubbed class as self
    replacing(Project::Models, :for, ->(*args, **kw) { seen = [ args, kw ]; answer }) do
      assert_same @answer, @project.models_panel(attached_node_ids: %w[a b])
    end

    assert_equal [ [ @project ], { attached_node_ids: %w[a b] } ], seen
  end

  test "kind_label is Project::Kind's label for this project's kind" do
    assert_equal Project::Kind.label("laser"), @project.kind_label
    refute_equal "Laser", @project.kind_label, "the label is Project::Kind's, never `kind.humanize`"
  end

  test "layout_document passes the layout through and reads the page off the stored columns" do
    seen = nil
    answer = @answer # a local: define_method runs the lambda with the stubbed class as self
    replacing(Project::LayoutDocument, :new, ->(*args, **kw) { seen = [ args, kw ]; answer }) do
      assert_same @answer, @project.layout_document(:layout, { "d" => "models" }, blocks: [ :b ], images: { "i" => "x.png" },
                                                                                   files: { "f" => "y.stl" })
    end

    assert_equal [ [ :layout, { "d" => "models" } ],
                   { blocks: [ :b ], images: { "i" => "x.png" }, files: { "f" => "y.stl" },
                     page: { "cover" => "n-cover" } } ], seen,
                 "the cover and nothing else: the README is the description, and the page never drafts the column"
  end

  test "Project.permitted_cover_ids is Project::Publication's batched answer" do
    seen = nil
    answer = @answer # a local: define_method runs the lambda with the stubbed class as self
    replacing(Project::Publication, :permitted_cover_ids, ->(*args) { seen = args; answer }) do
      assert_same @answer, Project.permitted_cover_ids(@user, [ @project ])
    end

    assert_equal [ @user, [ @project ] ], seen
  end

  private

  # The house stub helper (test/support/mcp_client.rb carries the same body; Minitest 6 has no
  # Object#stub). Replaces a SINGLETON method for the block, removing an inherited one after.
  def replacing(owner, name, replacement)
    mod = owner.singleton_class
    own = mod.instance_methods(false).include?(name)
    original = mod.instance_method(name)
    mod.define_method(name, &replacement)
    yield
  ensure
    own ? mod.define_method(name, original) : mod.remove_method(name)
  end
end
