# How a Node moves, and the syntax question a door asks before it mints a name. Both delegate to
# Node::Move, which implements them and holds the rules.
#
# Whether a name is taken in a folder, and the next free one, are asked of the user
# (User::LibraryAccess): they are questions about a library, and there is no node to ask.
module Node::Movable
  extend ActiveSupport::Concern

  class_methods do
    # The one definition of "a single, storable path segment" (Node::Move.valid_leaf_name?).
    # The syntax half of the door check CLAUDE.md §14b names; Library::ReservedNames is the other.
    def valid_leaf_name?(name) = Node::Move.valid_leaf_name?(name)
  end

  # Move this node under `parent_node_id` (nil = the library root), optionally renamed; a blank
  # `name` keeps the current one. Returns this node, reloaded. Raises what Node::Move raises:
  # Node::Move::Collision, Node::Move::InvalidName, and the port's FileLayer errors. The node_id
  # never changes.
  def move_to(parent_node_id:, name: nil) = Node::Move.new(self).to(parent_node_id:, name:)
end
