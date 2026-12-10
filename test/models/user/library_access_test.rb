require "test_helper"

# User::LibraryAccess's methods are doors onto the nested objects, nothing more. Each test replaces
# the object's method, then proves the user method reached it with the right arguments and handed
# back exactly what it returned. The objects' behaviour has its own tests (test/models/library/,
# test/models/node/).
class User::LibraryAccessTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "lib-access-#{SecureRandom.hex(4)}@example.com",
                         confirmed_at: Time.current, omniauth_signup: true)
  end

  # The house stub helper (text_file_creation_test.rb carries the same body; Minitest 6 has no stub).
  def replacing(owner, name, replacement)
    mod = owner.singleton_class
    own = mod.instance_methods(false).include?(name)
    original = mod.instance_method(name)
    mod.define_method(name, &replacement)
    yield
  ensure
    own ? mod.define_method(name, original) : mod.remove_method(name)
  end

  test "library_tree is a fresh Library::Tree of this user's own dirs" do
    @user.nodes.create!(node_id: "d-a", name: "a", kind: "dir")
    tree = @user.library_tree
    assert_instance_of Library::Tree, tree
    assert_equal [ "d-a" ], tree.dir_ids
    refute_same tree, @user.library_tree, "not memoised: a tree built before a mkdir must not answer after it"
  end

  # Asked of a second account, so the listing's user can only be the receiver: the account setup
  # made is the first row in the table, and a door that reached for it would pass on @user alone.
  test "library_listing is Library::Listing.for this user, with the options as the caller gave them" do
    later = User.create!(email: "lib-access-later-#{SecureRandom.hex(4)}@example.com",
                         confirmed_at: Time.current, omniauth_signup: true)

    flat = later.library_listing(exts: %w[stl], query: "leg", sort: "modified", dir: "desc", show_hidden: true)
    assert_instance_of Library::Listing::Flat, flat
    assert_same later, flat.user
    assert_equal [ %w[stl], "leg", "modified", "desc" ], [ flat.exts, flat.query, flat.sort, flat.dir ]
    assert_predicate flat, :show_hidden?

    in_folder = @user.library_listing(sort: "type", dir: "asc", show_hidden: false)
    assert_instance_of Library::Listing::InFolder, in_folder, "no filter and no search is one folder"
    assert_same @user, in_folder.user
    assert_equal [ [], nil, "type", "asc" ], [ in_folder.exts, in_folder.query, in_folder.sort, in_folder.dir ]
    assert_not_predicate in_folder, :show_hidden?
  end

  test "ensure_library_path! reaches Library::Folder.ensure_path! and returns its result" do
    result = Object.new
    seen = nil
    replacing(Library::Folder, :ensure_path!, ->(user, segments) { seen = [ user, segments ]; result }) do
      assert_same result, @user.ensure_library_path!([ "Models", "lamp" ])
    end
    assert_equal [ @user, [ "Models", "lamp" ] ], seen
  end

  test "create_library_folder! reaches Library::Folder.create_child! and returns its result" do
    result = Object.new
    seen = nil
    replacing(Library::Folder, :create_child!, ->(user, **kw) { seen = [ user, kw ]; result }) do
      assert_same result, @user.create_library_folder!(parent_node_id: "d-p", name: "sub")
    end
    assert_equal [ @user, { parent_node_id: "d-p", name: "sub" } ], seen
  end

  test "save_library_file reaches Node::TextSave.call and returns its result" do
    result = Object.new
    seen = nil
    node = @user.nodes.create!(node_id: "n-t", name: "a.txt", kind: "file")
    replacing(Node::TextSave, :call, ->(**kw) { seen = kw; result }) do
      assert_same result, @user.save_library_file(node:, parent_node_id: "d-p", name: "a.txt",
                                                   body: "hi", base_token: "t-1", repo_root_node_id: "d-r")
    end
    assert_equal({ user: @user, node:, parent_node_id: "d-p", name: "a.txt", body: "hi",
                   base_token: "t-1", repo_root_node_id: "d-r" }, seen)

    replacing(Node::TextSave, :call, ->(**kw) { seen = kw; result }) do
      @user.save_library_file(node: nil, parent_node_id: "d-p", name: "b.txt", body: "", base_token: nil)
    end
    assert_nil seen.fetch(:repo_root_node_id), "an omitted repo root is nil, as Node::TextSave's own default"
  end
end
