require "test_helper"

# Most of User::LibraryAccess's methods are doors onto the nested objects, nothing more. Each of
# those tests replaces the object's method, then proves the user method reached it with the right
# arguments and handed back exactly what it returned. The objects' behaviour has its own tests
# (test/models/library/, test/models/node/).
#
# The two name questions are answered in the module itself, so their rules are tested here, on rows.
# The two version-stack verbs are too, and are tested beside the rows they write
# (test/models/stack_exclusion_test.rb).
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

  test "save_library_file reaches Node::TextSave.save and returns its result" do
    result = Object.new
    seen = nil
    node = @user.nodes.create!(node_id: "n-t", name: "a.txt", kind: "file")
    replacing(Node::TextSave, :save, ->(**kw) { seen = kw; result }) do
      assert_same result, @user.save_library_file(node:, parent_node_id: "d-p", name: "a.txt",
                                                   body: "hi", base_token: "t-1", repo_root_node_id: "d-r")
    end
    assert_equal({ user: @user, node:, parent_node_id: "d-p", name: "a.txt", body: "hi",
                   base_token: "t-1", repo_root_node_id: "d-r" }, seen)

    replacing(Node::TextSave, :save, ->(**kw) { seen = kw; result }) do
      @user.save_library_file(node: nil, parent_node_id: "d-p", name: "b.txt", body: "", base_token: nil)
    end
    assert_nil seen.fetch(:repo_root_node_id), "an omitted repo root is nil, as Node::TextSave's own default"
  end

  # Asked of a second account for the same reason as the listing above: a door that read the bytes
  # as some other user would pass on @user alone, the first row in the table.
  test "read_library_bytes reaches Node::Bytes.read as this user, by id, and returns its result" do
    later = User.create!(email: "lib-access-later-#{SecureRandom.hex(4)}@example.com",
                         confirmed_at: Time.current, omniauth_signup: true)
    result = Object.new
    seen = nil
    replacing(Node::Bytes, :read, ->(user, **kw) { seen = [ user, kw ]; result }) do
      assert_same result, later.read_library_bytes(node_id: "n-x", version_id: "v-3")
      assert_equal [ later, { node_id: "n-x", version_id: "v-3" } ], seen
      assert_same result, later.read_library_bytes(node_id: "n-y")
      assert_equal [ later, { node_id: "n-y", version_id: nil } ], seen, "no version is the current content"
    end
  end

  # Asked of a second account for the same reason again: a reset built for the wrong user forgets
  # someone else's catalog, and against the first row in the table it would pass on @user alone.
  test "reset_library_catalog! runs a Library::Reset built for this user and returns its result" do
    later = User.create!(email: "lib-access-later-#{SecureRandom.hex(4)}@example.com",
                         confirmed_at: Time.current, omniauth_signup: true)
    result = Object.new
    reset = Object.new
    reset.define_singleton_method(:run) { result }
    seen = []
    replacing(Library::Reset, :new, ->(user) { seen << user; reset }) do
      assert_same result, later.reset_library_catalog!
    end
    assert_equal [ later ], seen
  end

  # --- library_name_taken?: the predicate a move raises Node::Move::Collision on ----------------

  def node!(node_id, name, user: @user, **attrs)
    user.nodes.create!(node_id:, name:, kind: "file", parent_node_id: "d-p", **attrs)
  end

  test "a name is taken when a live node holds it under that parent" do
    node!("n-held", "bracket.stl")

    assert @user.library_name_taken?(parent_node_id: "d-p", name: "bracket.stl", except_node_id: nil)
    refute @user.library_name_taken?(parent_node_id: "d-p", name: "plate.stl", except_node_id: nil),
           "another name in the same folder is free"
    refute @user.library_name_taken?(parent_node_id: "d-q", name: "bracket.stl", except_node_id: nil),
           "the same name in another folder is free"
    refute @user.library_name_taken?(parent_node_id: nil, name: "bracket.stl", except_node_id: nil),
           "the library root is a folder of its own"
  end

  test "a name at the library root is taken by a live node there" do
    node!("n-root", "bracket.stl", parent_node_id: nil)

    assert @user.library_name_taken?(parent_node_id: nil, name: "bracket.stl", except_node_id: nil)
  end

  # A tombstone holds no name: the file is in the trash, and refusing its name would make a folder
  # that looks empty reject an upload.
  test "a tombstone does not hold its name" do
    node!("n-gone", "bracket.stl", deleted: true)

    refute @user.library_name_taken?(parent_node_id: "d-p", name: "bracket.stl", except_node_id: nil)
  end

  # `except_node_id` is what makes a rename in place, or a move onto where the file already is, legal
  # instead of a collision with itself. It excuses that one node and no other.
  test "a node does not take its own name, and excusing one node excuses no other" do
    node!("n-self", "bracket.stl")

    refute @user.library_name_taken?(parent_node_id: "d-p", name: "bracket.stl", except_node_id: "n-self")
    assert @user.library_name_taken?(parent_node_id: "d-p", name: "bracket.stl", except_node_id: "n-other")
  end

  # node_id is unique per user, not across the table, so two libraries can each hold a folder with
  # the same id. The other account's file under that id must not make this account's name taken.
  test "another user's node under the same parent id does not take the name" do
    other = User.create!(email: "lib-access-other-#{SecureRandom.hex(4)}@example.com",
                         confirmed_at: Time.current, omniauth_signup: true)
    node!("n-theirs", "bracket.stl", user: other)

    refute @user.library_name_taken?(parent_node_id: "d-p", name: "bracket.stl", except_node_id: nil)
    assert other.library_name_taken?(parent_node_id: "d-p", name: "bracket.stl", except_node_id: nil)
  end

  # --- available_library_name: the name the conflict prompt offers ------------------------------

  # "(2)", never "(1)": the file already there is the first.
  test "the first suggestion is the name with (2) before its extension" do
    node!("n-held", "bracket.stl")

    assert_equal "bracket (2).stl", @user.available_library_name(parent_node_id: "d-p", name: "bracket.stl")
    assert_equal "README (2)", @user.available_library_name(parent_node_id: "d-p", name: "README"),
                 "a name with no extension takes the suffix at its end"
  end

  test "a taken suffix is skipped for the next free one" do
    node!("n-2", "bracket (2).stl")
    node!("n-3", "bracket (3).stl")
    node!("n-5", "bracket (5).stl")

    assert_equal "bracket (4).stl", @user.available_library_name(parent_node_id: "d-p", name: "bracket.stl")
  end

  # What does not hold a name does not use up a suffix either: a tombstone, a file in another
  # folder, and another user's file under the same parent id.
  test "only this user's live nodes under that parent use up a suffix" do
    other = User.create!(email: "lib-access-other-#{SecureRandom.hex(4)}@example.com",
                         confirmed_at: Time.current, omniauth_signup: true)
    node!("n-gone", "bracket (2).stl", deleted: true)
    node!("n-elsewhere", "bracket (2).stl", parent_node_id: "d-q")
    node!("n-theirs", "bracket (2).stl", user: other)

    assert_equal "bracket (2).stl", @user.available_library_name(parent_node_id: "d-p", name: "bracket.stl")
  end

  # nil is an answer, not a failure: the prompt then explains without offering a button.
  test "with (2) through HIGHEST_SUFFIX all taken there is no suggestion" do
    (2..Node::Move::HIGHEST_SUFFIX).each { |i| node!("n-#{i}", "bracket (#{i}).stl") }

    assert_nil @user.available_library_name(parent_node_id: "d-p", name: "bracket.stl")

    @user.nodes.find_by!(node_id: "n-#{Node::Move::HIGHEST_SUFFIX}").update!(deleted: true)
    assert_equal "bracket (#{Node::Move::HIGHEST_SUFFIX}).stl",
                 @user.available_library_name(parent_node_id: "d-p", name: "bracket.stl"),
                 "the last suffix is tried: HIGHEST_SUFFIX is the highest, not one past it"
  end

  # A candidate no filesystem can hold is not free, it is unusable. The name itself is at the limit
  # and storable; every suffixed form of it is over, so there is nothing to offer.
  test "a suggestion over MAX_NAME_BYTES is never offered" do
    at_the_limit = "#{'a' * (Node::Move::MAX_NAME_BYTES - 4)}.stl"
    assert_equal Node::Move::MAX_NAME_BYTES, at_the_limit.bytesize

    assert_nil @user.available_library_name(parent_node_id: "d-p", name: at_the_limit)

    just_fits = "#{'a' * (Node::Move::MAX_NAME_BYTES - 8)}.stl"
    suggestion = @user.available_library_name(parent_node_id: "d-p", name: just_fits)
    assert_equal "#{'a' * (Node::Move::MAX_NAME_BYTES - 8)} (2).stl", suggestion
    assert_equal Node::Move::MAX_NAME_BYTES, suggestion.bytesize, "a suggestion exactly at the limit is usable"
  end

  test "live_nodes indexes this user's live nodes by id, in one query, and none for no ids" do
    live = @user.nodes.create!(node_id: "n-live", name: "a.stl", kind: "file")
    @user.nodes.create!(node_id: "n-dead", name: "b.stl", kind: "file", deleted: true)
    other = User.create!(email: "lib-other-#{SecureRandom.hex(4)}@example.com", confirmed_at: Time.current,
                         omniauth_signup: true)
    other.nodes.create!(node_id: "n-theirs", name: "c.stl", kind: "file")

    queries = []
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |_, _, _, _, payload|
      queries << payload[:sql] unless payload[:name].in?([ "SCHEMA", "TRANSACTION" ])
    end
    found = @user.live_nodes([ "n-live", "n-dead", "n-theirs", "n-missing", nil, "n-live" ])
    empty = [ @user.live_nodes([]), @user.live_nodes([ nil ]) ]
    ActiveSupport::Notifications.unsubscribe(sub)

    assert_equal({ "n-live" => live }, found)
    assert_equal [ {}, {} ], empty
    assert_equal 1, queries.size, "one query for the ids, none for an empty list"
  end
end
