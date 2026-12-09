# Move a library node to a new parent (optionally under a new name) through FileLayer.current.move,
# on every backend. Controllers call this and never reach into the port themselves.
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

  # The highest suffix tried, not a count: "(2)" through "(9)".
  HIGHEST_SUFFIX = 9

  # Bytes, not characters: 255 is what ext4, APFS and NTFS enforce for one component (NTFS counts
  # UTF-16 units, so bytes is the conservative floor). A name syncs to every device, so a length
  # no client can create is a file that cannot be written down. Nothing else bounds it.
  MAX_NAME_BYTES = 255

  def self.call(user, node:, new_parent_node_id:, new_name: nil)
    new(user).call(node:, new_parent_node_id:, new_name:)
  end

  # The first free "<base> (n)<ext>" under `parent_node_id`, or nil if every suffix up to
  # HIGHEST_SUFFIX is taken. A candidate over MAX_NAME_BYTES is not free, it is unusable, so a long
  # base answers nil rather than offering a button that cannot work.
  def self.available_name(user, parent_node_id:, name:)
    ext  = File.extname(name)
    base = File.basename(name, ext)
    taken = user.nodes.present.where(parent_node_id:).pluck(:name).to_set
    (2..HIGHEST_SUFFIX).each do |i|
      candidate = "#{base} (#{i})#{ext}"
      next if candidate.bytesize > MAX_NAME_BYTES
      return candidate unless taken.include?(candidate)
    end
    nil
  end

  # The one definition of "a single, storable path segment". Every door that mints a leaf name
  # must ask this (CLAUDE.md §14b); a second private copy is how the doors drift. #leaf! is the
  # raising form.
  def self.valid_leaf_name?(name)
    name.is_a?(String) && name.present? &&
      !name.include?("/") && !name.include?("\\") && !name.include?("\0") &&
      name != "." && name != ".." && name.bytesize <= MAX_NAME_BYTES
  end

  # The exact predicate #call raises Collision on, shared so the conflict prompt cannot claim a
  # collision #call would not.
  def self.collision?(user, parent_node_id:, name:, except_node_id:)
    user.nodes.present.where(parent_node_id:, name:)
        .where.not(node_id: except_node_id).exists?
  end

  def initialize(user)
    @user = user
  end

  def call(node:, new_parent_node_id:, new_name: nil)
    name = new_name.presence || node.name
    own_live_node!(node)
    live_dir!(new_parent_node_id)
    leaf!(name)
    collision!(node, new_parent_node_id, name)

    apply_move(node, new_parent_node_id, name)
    node
  end

  private

  # The source must be this user's, and live. `call` takes a loaded node object, so no user scope
  # is consulted unless this one is: handed another tenant's node, a move would change their row
  # without their devices being told. NotFound (a 404), the same answer the port gives a foreign id.
  def own_live_node!(node)
    unless node.user_id == @user.id
      raise FileLayer::NotFound, "node #{node.node_id.inspect} does not belong to this user"
    end
    return unless node.deleted?
    raise FileLayer::NotFound, "node #{node.node_id.inspect} is deleted"
  end

  # nil means the library root. Anything else must be a live directory of this user's; otherwise a
  # stale id or a file's id reparents the node under something no device has.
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
  # around, and saves a port round trip.
  def collision!(node, parent_node_id, name)
    return unless self.class.collision?(@user, parent_node_id:, name:, except_node_id: node.node_id)

    raise Collision, name
  end

  # The reload is the return value. The port updates its own instance, so without it the caller's
  # object keeps the pre-move name, parent and storage_path. ChunkRemote#move's deferred pull relies
  # on callers reading the reload rather than what `move` returns (CLAUDE.md §14a).
  def apply_move(node, new_parent_node_id, name)
    FileLayer.current.move(@user, node_id: node.node_id,
                           new_parent_node_id:, new_name: name)
    node.reload
  end
end
