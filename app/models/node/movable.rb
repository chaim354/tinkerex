# How a Node moves, and the questions a door asks before it mints or moves a name. Every method
# here delegates to Node::Move, which stays the implementation and carries the whole argument
# (the one door, the input guards, the collision pre-check, the reload); this is only the shape a
# caller outside the models reads: `node.move_to(...)`, `Node.valid_leaf_name?(name)`.
module Node::Movable
  extend ActiveSupport::Concern

  class_methods do
    # THE ONE DEFINITION OF "this is a single, storable path segment" (Node::Move.valid_leaf_name?).
    # The syntax half of the door check CLAUDE.md §14b names; Library::ReservedNames is the other.
    def valid_leaf_name?(name) = Node::Move.valid_leaf_name?(name)

    # Is `name` already held under `parent_node_id` by a LIVE node that is not `except_node_id`?
    # The exact predicate a move raises Node::Move::Collision on (Node::Move.collision?).
    def name_taken?(user, parent_node_id:, name:, except_node_id:)
      Node::Move.collision?(user, parent_node_id:, name:, except_node_id:)
    end

    # The first free "<base> (n)<ext>" under `parent_node_id`, or nil (Node::Move.available_name).
    def available_name(user, parent_node_id:, name:)
      Node::Move.available_name(user, parent_node_id:, name:)
    end
  end

  # Move this node under `parent_node_id` (nil = the library root), optionally renamed; a blank
  # `name` keeps the current one. Returns this node, reloaded. Raises what Node::Move raises:
  # Node::Move::Collision, Node::Move::InvalidName, and the port's FileLayer errors. The node_id
  # never changes.
  def move_to(parent_node_id:, name: nil)
    Node::Move.call(user, node: self, new_parent_node_id: parent_node_id, new_name: name)
  end
end
