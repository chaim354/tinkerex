# What a user does to and asks of their own library's catalog, in the shape a caller outside the
# models reads: `current_user.library_tree`, `current_user.ensure_library_path!(segments)`. Each
# method delegates to the nested object that stays the implementation and carries the argument
# (Library::Tree, Library::Folder, Node::TextSave); arguments and return values are theirs.
#
# NOT NAMED `User::Library`: inside User's class body that constant would win the lookup of every
# bare `Library::...` written there.
module User::LibraryAccess
  extend ActiveSupport::Concern

  # A FRESH in-memory index of this user's live directories, one pluck (Library::Tree). Deliberately
  # NOT memoised on the user: a tree built before a mkdir in the same request must not answer for
  # after it. A caller that wants one tree per request keeps it itself, as the controllers do.
  def library_tree = Library::Tree.new(self)

  # Find-or-create every segment of a folder path from the library root; returns the leaf dir Node
  # (Library::Folder.ensure_path!).
  def ensure_library_path!(segments) = Library::Folder.ensure_path!(self, segments)

  # Find-or-create ONE folder named `name` under `parent_node_id` (nil = the library root); returns
  # its dir Node (Library::Folder.create_child!).
  def create_library_folder!(parent_node_id:, name:)
    Library::Folder.create_child!(self, parent_node_id:, name:)
  end

  # Rewrite `node` with `body`, or CREATE `name` under `parent_node_id` when `node` is nil, behind
  # the stale check; returns a Node::TextSave::Result and raises the port's errors unchanged
  # (Node::TextSave.call, whose header holds every rule).
  def save_library_file(node:, parent_node_id:, name:, body:, base_token:, repo_root_node_id: nil)
    Node::TextSave.call(user: self, node:, parent_node_id:, name:, body:, base_token:, repo_root_node_id:)
  end
end
