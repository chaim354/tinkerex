# What a user does to and asks of their own library's catalog. Most methods delegate to the object
# that implements them (Library::Tree, Library::Listing, Library::Folder, Library::Reset,
# Node::TextSave, Node::Bytes); arguments, return values and the rules are theirs. The two name
# questions (#library_name_taken?, #available_library_name) and the two version-stack verbs
# (#pull_out_of_stack!, #put_back_in_stack!) are answered here: they are asked of a folder or a
# file by its id, and an id means nothing outside the library it belongs to.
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
    Node::TextSave.save(user: self, node:, parent_node_id:, name:, body:, base_token:, repo_root_node_id:)
  end

  # A library file's bytes through the port (Node::Bytes.read), for a caller holding a node_id and
  # no row (GeneratePreviewJob). A caller holding the row asks it: Node#read_bytes.
  def read_library_bytes(node_id:, version_id: nil) = Node::Bytes.read(self, node_id:, version_id:)

  # { node_id => Node } for the live nodes among `node_ids`, in one query; an absent key means
  # tombstoned or gone. Liveness is the catalog's, never the port's: an unmounted share must not
  # make every attachment read as gone (the PageNodes concern has the full argument).
  def live_nodes(node_ids)
    ids = node_ids.compact.uniq
    ids.empty? ? {} : nodes.present.where(node_id: ids).index_by(&:node_id)
  end

  # Is `name` already held under `parent_node_id` (nil = the library root) by a live node that is
  # not `except_node_id`? The exact predicate a move raises Node::Move::Collision on, shared so the
  # conflict prompt cannot claim a collision a move would not.
  def library_name_taken?(parent_node_id:, name:, except_node_id:)
    nodes.present.where(parent_node_id:, name:)
         .where.not(node_id: except_node_id).exists?
  end

  # The first free "<base> (n)<ext>" under `parent_node_id`, or nil if every suffix up to
  # Node::Move::HIGHEST_SUFFIX is taken. A candidate over Node::Move::MAX_NAME_BYTES is not free,
  # it is unusable, so a long base answers nil rather than offering a button that cannot work.
  def available_library_name(parent_node_id:, name:)
    ext  = File.extname(name)
    base = File.basename(name, ext)
    taken = nodes.present.where(parent_node_id:).pluck(:name).to_set
    (2..Node::Move::HIGHEST_SUFFIX).each do |i|
      candidate = "#{base} (#{i})#{ext}"
      next if candidate.bytesize > Node::Move::MAX_NAME_BYTES
      return candidate unless taken.include?(candidate)
    end
    nil
  end

  # Start the catalog over, keeping the maker's own records (Library::Reset holds the rules).
  def reset_library_catalog! = Library::Reset.new(self).run

  # Pull the file `node_id` out of its version stack, to be shown alone (StackExclusion). Idempotent:
  # pulling out a file already out answers its row. Raises RecordInvalid for a node that is not a
  # live file of this user. `to_s`, because the id is one file's: ActiveRecord reads an Array as
  # IN (...), and a list would then answer the row of whichever file in it is already out.
  def pull_out_of_stack!(node_id)
    stack_exclusions.find_or_create_by!(node_id: node_id.to_s)
  rescue ActiveRecord::RecordNotUnique
    # Two requests raced past the uniqueness check; the unique index chose one.
    stack_exclusions.find_by!(node_id: node_id.to_s)
  end

  # Idempotent: true when a row was removed, false when the file was never pulled out.
  def put_back_in_stack!(node_id)
    stack_exclusions.where(node_id: node_id.to_s).delete_all.positive?
  end
end
