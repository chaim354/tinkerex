require "test_helper"

# The two-door move, one test class per door — the same shape as library_folder_test.rb, and for
# the same reason: the branch IS the thing under test, so a single ambient-backend run would
# exercise whichever door CI happened to pick and call the other one covered.
class MoveNodeTest < ActiveSupport::TestCase
  # Share branch: port_writable → FileLayer.current.move, which renames the real file AND
  # updates the node row. Exercises the same code path s3 takes.
  class ShareBranch < MoveNodeTest
    setup do
      @root = Dir.mktmpdir("mn-share")
      FileLayer.current = FileLayer::Share.new(root: @root)
      @user = User.create!(email: "mns-#{SecureRandom.hex(4)}@example.com",
                           confirmed_at: Time.current, omniauth_signup: true)
      FileUtils.mkdir_p(File.join(@root, "desk-lamp"))
      File.binwrite(File.join(@root, "bracket.stl"), "solid\n")
      @dest = @user.nodes.create!(node_id: "dir-dest", name: "desk-lamp", kind: "dir",
                                  storage_path: "desk-lamp")
      @node = @user.nodes.create!(node_id: "f-1", name: "bracket.stl", kind: "file",
                                  storage_path: "bracket.stl", size: 6)
    end
    teardown do
      FileLayer.reset!
      FileUtils.remove_entry(@root) if @root && File.exist?(@root)
    end

    test "moves the real file through the port and keeps the node_id" do
      Node::Move.new(@node).to(parent_node_id: "dir-dest")

      assert File.exist?(File.join(@root, "desk-lamp", "bracket.stl")),
             "the bytes must actually move on a share"
      refute File.exist?(File.join(@root, "bracket.stl"))
      @node.reload
      assert_equal "desk-lamp/bracket.stl", @node.storage_path
      assert_equal "dir-dest", @node.parent_node_id
      assert_equal "f-1", @node.node_id
    end

    # THE RETURNED OBJECT, deliberately not a reloaded one — reloading here would test the DB,
    # which the test above already does, and would stay green with port_move's reload deleted.
    # The port updates its OWN instance of the node, so without that reload `to` hands back
    # the caller's stale object and a caller rendering `node.name` after a rename shows the old
    # name on share/s3 while chunk shows the new one.
    test "returns a node carrying the port's new name, not the caller's stale copy" do
      moved = Node::Move.new(@node).to(parent_node_id: "dir-dest", name: "bracket (2).stl")

      assert_equal "bracket (2).stl", moved.name
      assert_equal "desk-lamp/bracket (2).stl", moved.storage_path
      assert_equal "dir-dest", moved.parent_node_id
    end

    test "raises Collision before touching the disk when the name is taken" do
      File.binwrite(File.join(@root, "desk-lamp", "bracket.stl"), "other\n")
      @user.nodes.create!(node_id: "f-2", name: "bracket.stl", kind: "file",
                          parent_node_id: "dir-dest", storage_path: "desk-lamp/bracket.stl")

      assert_raises(Node::Move::Collision) do
        Node::Move.new(@node).to(parent_node_id: "dir-dest")
      end
      assert_equal "other\n", File.read(File.join(@root, "desk-lamp", "bracket.stl")),
                   "the existing file must be untouched"
      assert File.exist?(File.join(@root, "bracket.stl")), "the source must be untouched"
    end
  end

  # A DOOR THAT CHECKS NOTHING, which is what FileLayer::ChunkRemote#move is for the destination
  # parent. Share#move and S3#move refuse a foreign or stale parent themselves, in the same words,
  # so against either of them Node::Move's own guards could be deleted with every test green. This
  # port records what it was asked and refuses nothing: a guard that lets a move through is a move
  # the test sees.
  class UncheckedDoor < MoveNodeTest
    setup do
      @asked = asked = []
      port = Object.new
      port.define_singleton_method(:move) { |user, **kw| asked << [ user, kw ] }
      FileLayer.current = port
      @user = User.create!(email: "mnu-#{SecureRandom.hex(4)}@example.com",
                           confirmed_at: Time.current, omniauth_signup: true)
      @user.nodes.create!(node_id: "dir-dest", name: "desk-lamp", kind: "dir")
      @node = @user.nodes.create!(node_id: "f-1", name: "bracket.stl", kind: "file")
    end

    # THE USER IS THE NODE'S OWN. Nothing else names one, so this is the only tenant a move can
    # act as. Asked of a second account holding the same ids, so the answer can only have come
    # from the node: the account setup made is the first row in the table. The blank name is the
    # "keep it" spelling a move without a rename sends.
    test "asks the port as the node's own user, keeping the node's name when none is given" do
      later = User.create!(email: "mnu-later-#{SecureRandom.hex(4)}@example.com",
                           confirmed_at: Time.current, omniauth_signup: true)
      later.nodes.create!(node_id: "dir-dest", name: "desk-lamp", kind: "dir")
      theirs = later.nodes.create!(node_id: "f-1", name: "bracket.stl", kind: "file")

      Node::Move.new(theirs).to(parent_node_id: "dir-dest", name: "plate.stl")
      Node::Move.new(theirs).to(parent_node_id: nil, name: "")

      assert_equal [ later, later ], @asked.map(&:first)
      assert_equal [ { node_id: "f-1", new_parent_node_id: "dir-dest", new_name: "plate.stl" },
                     { node_id: "f-1", new_parent_node_id: nil, new_name: "bracket.stl" } ], @asked.map(&:last)
    end

    # A MOVE STAYS INSIDE THE NODE'S OWN LIBRARY. The destination arrives as a bare id, and an id
    # means nothing outside its tenant: another user's live folder is found by an unscoped lookup,
    # and the node would then be reparented under a directory its own library does not hold.
    test "another user's folder is not a destination, and nothing is asked of the port" do
      other = User.create!(email: "mnu-other-#{SecureRandom.hex(4)}@example.com",
                           confirmed_at: Time.current, omniauth_signup: true)
      other.nodes.create!(node_id: "dir-theirs", name: "theirs", kind: "dir")

      assert_raises(FileLayer::NotFound) { Node::Move.new(@node).to(parent_node_id: "dir-theirs") }

      assert_empty @asked, "the port was asked to move a file into another user's folder"
      @node.reload
      assert_nil @node.parent_node_id
      assert_equal "bracket.stl", @node.name
    end

    # THE OTHER HALF OF THE SOURCE CHECK, and the only half left: a tombstone is not moved.
    test "a deleted node is refused, and nothing is asked of the port" do
      @node.update!(deleted: true)

      assert_raises(FileLayer::NotFound) { Node::Move.new(@node).to(parent_node_id: "dir-dest") }
      assert_empty @asked
    end
  end
end
