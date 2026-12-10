# Move a library node to a new parent (optionally under a new name) through FileLayer.current.move,
# on every backend. Controllers call this and never reach into the port themselves.
#
# Built from the node, and it acts as the node's own user: the node already names one, and a user
# passed beside it could only disagree with it.
#
# The node_id never changes: that is what makes a move safe on the user's behalf, since every
# attachment, BOM link and tag keeps pointing at the same file.
#
# The input guards below exist because the doors do not validate alike. Share#move and S3#move
# refuse a bad source or parent themselves, but FileLayer::ChunkRemote#move checks neither the
# destination parent nor the leaf name, and a bad one there is broadcast to every device. A class whose job is to hide the
# difference between the doors cannot let them disagree about what is valid.
#
# Not checked: a cycle (moving a directory under its own descendant). Every caller moves a file
# today: Project::Attacher, Project::Intake#place, Projects::AttachmentRelocationsController, and
# Node::Movable#move_to, whose callers Files::RenamesController and Files::MovesController refuse
# folders (FileRenaming::FOLDERS_NOT_YET). The first caller that can pass a `dir` must bring a walk up
# from the new parent by `parent_node_id` that refuses on meeting the moved node, with a seen-set.
# `parent_node_id` has no constraint against a cycle, and the capped tree walks elsewhere would
# stop and answer wrong rather than hang. (On share, rename() refuses with EINVAL, surfaced as the
# retryable FetchError, which is the wrong answer.)
class Node::Move
  # A live node already holds the destination name. The caller decides what to do about it.
  Collision = Class.new(StandardError)

  # The requested name is not a single path segment. An ArgumentError subclass so existing
  # `rescue ArgumentError` still catches it, while a caller can rescue only this and let a real
  # programming error (a bare ArgumentError) 500.
  InvalidName = Class.new(ArgumentError)

  # The highest suffix tried, not a count: "(2)" through "(9)". User#available_library_name reads it.
  HIGHEST_SUFFIX = 9

  # Bytes, not characters: 255 is what ext4, APFS and NTFS enforce for one component (NTFS counts
  # UTF-16 units, so bytes is the conservative floor). A name syncs to every device, so a length
  # no client can create is a file that cannot be written down. Nothing else bounds it.
  MAX_NAME_BYTES = 255

  # The one definition of "a single, storable path segment". Every door that mints a leaf name
  # must ask this (CLAUDE.md §14b); a second private copy is how the doors drift. #leaf! is the
  # raising form.
  def self.valid_leaf_name?(name)
    name.is_a?(String) && name.present? &&
      !name.include?("/") && !name.include?("\\") && !name.include?("\0") &&
      name != "." && name != ".." && name.bytesize <= MAX_NAME_BYTES
  end

  def initialize(node)
    @node = node
    @user = node.user
  end

  # Move the node under `parent_node_id` (nil = the library root); a blank `name` keeps its own.
  # Returns the node, reloaded.
  def to(parent_node_id:, name: nil)
    name = name.presence || @node.name
    live_node!
    live_dir!(parent_node_id)
    leaf!(name)
    collision!(parent_node_id, name)

    apply_move(parent_node_id, name)
    @node
  end

  private

  # The source must be live. Whose it is is not asked: a move acts as the node's own user, so a
  # caller must have loaded the node through the acting user's scope (`current_user.nodes`), which
  # every door does. NotFound (a 404), the same answer the port gives a deleted id.
  def live_node!
    return unless @node.deleted?
    raise FileLayer::NotFound, "node #{@node.node_id.inspect} is deleted"
  end

  # nil means the library root. Anything else must be a live directory of this user's; otherwise a
  # stale id or a file's id reparents the node under something no device has. Looked up through
  # the user's own nodes, which is what keeps a move inside the node's library: another user's
  # directory id is not found.
  def live_dir!(parent_node_id)
    return if parent_node_id.blank?
    return if @user.nodes.present.exists?(node_id: parent_node_id, kind: "dir")
    raise FileLayer::NotFound, "parent #{parent_node_id.inspect} is not a live directory"
  end

  # A non-string is refused, never coerced. `params[:new_name]` can arrive as an Array or Hash: an
  # Array slips past `include?("/")`, and coercing with `.to_s` would validate a string while the
  # door below stores the Array it was handed. Refusing keeps a garbage param a flash, not a 500.
  # Backslash counts as a separator because on Windows (CfAPI) it is one.
  def leaf!(name)
    return if self.class.valid_leaf_name?(name)

    raise InvalidName, "#{name.inspect} is not a valid file name"
  end

  # `except_node_id` makes a no-op move legal rather than a collision with itself. The port refuses
  # a taken name too; this check exists for the domain-specific Collision the rename prompt is built
  # around, and saves a port round trip. User#library_name_taken? is the predicate, shared with the
  # conflict prompt so it cannot claim a collision a move would not raise.
  def collision!(parent_node_id, name)
    return unless @user.library_name_taken?(parent_node_id:, name:, except_node_id: @node.node_id)

    raise Collision, name
  end

  # The reload is the return value. The port updates its own instance, so without it the caller's
  # object keeps the pre-move name, parent and storage_path. ChunkRemote#move's deferred pull relies
  # on callers reading the reload rather than what `move` returns (CLAUDE.md §14a).
  def apply_move(parent_node_id, name)
    FileLayer.current.move(@user, node_id: @node.node_id,
                           new_parent_node_id: parent_node_id, new_name: name)
    @node.reload
  end
end
