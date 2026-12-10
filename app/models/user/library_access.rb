# What a user does to and asks of their own library's catalog. Each method delegates to the object
# that implements it (Library::Tree, Library::Listing, Library::Folder, Node::TextSave); arguments,
# return values and the rules are theirs.
#
# Not named `User::Library`: inside User's class body that constant would win the lookup of every
# bare `Library::...` written there.
module User::LibraryAccess
  extend ActiveSupport::Concern

  # A fresh in-memory index of this user's live directories, one pluck. Not memoised on the user:
  # a tree built before a mkdir in the same request must not answer for after it.
  def library_tree = Library::Tree.new(self)

  # What the Files page lists for this request: one folder's children, or every match for a type
  # filter or a search (Library::Listing.for). `options` are the listing's own.
  def library_listing(**options) = Library::Listing.for(self, **options)

  # Find-or-create every segment of a folder path from the library root; returns the leaf dir Node
  # (Library::Folder.ensure_path!).
  def ensure_library_path!(segments) = Library::Folder.ensure_path!(self, segments)

  # Find-or-create one folder named `name` under `parent_node_id` (nil = the library root); returns
  # its dir Node (Library::Folder.create_child!).
  def create_library_folder!(parent_node_id:, name:)
    Library::Folder.create_child!(self, parent_node_id:, name:)
  end

  # Rewrite `node` with `body`, or create `name` under `parent_node_id` when `node` is nil, behind
  # the stale check (Node::TextSave holds the rules).
  def save_library_file(node:, parent_node_id:, name:, body:, base_token:, repo_root_node_id: nil)
    Node::TextSave.call(user: self, node:, parent_node_id:, name:, body:, base_token:, repo_root_node_id:)
  end
end
