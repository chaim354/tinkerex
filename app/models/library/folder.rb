# Ensure a library folder path exists and return its leaf dir Node, find-or-creating each segment.
#
# A missing segment goes through one door on every backend, FileLayer.current.mkdir; callers never
# reach the port's mkdir directly.
class Library::Folder
  def self.ensure_path!(user, segments)
    new(user).ensure_path!(segments)
  end

  def self.create_child!(user, parent_node_id:, name:)
    new(user).create_child!(parent_node_id:, name:)
  end

  def initialize(user)
    @user = user
  end

  def ensure_path!(segments)
    parent = nil # nil = library root
    segments.each { |name| parent = ensure_segment(parent&.node_id, name) }
    parent
  end

  # Create (or find) one child dir under `parent_node_id` (nil = library root), for the chooser's
  # "New Folder".
  def create_child!(parent_node_id:, name:)
    ensure_segment(parent_node_id, name)
  end

  private

  # The catalog lookup first is for query cost, not correctness: every adapter's mkdir is already
  # idempotent. The segment usually exists already, and skipping straight to the port costs a port
  # round trip per segment (an HTTP one on chunk_remote) on the common path.
  # library_folder_test.rb's query-cost guard pins this.
  def ensure_segment(parent_node_id, name)
    existing = @user.nodes.present.find_by(parent_node_id:, name:, kind: "dir")
    return existing if existing

    info = FileLayer.current.mkdir(@user, parent_node_id:, name:)
    @user.nodes.find_by!(node_id: info.node_id)
  end
end
