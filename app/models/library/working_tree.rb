module Library
  # Is this node inside a git working tree, and if so where does that tree start? The one
  # implementation of the question; Project::Attacher asks it too.
  #
  # The root is the marker's parent. Library::RepoMetadata keeps the `.git` directory node indexed
  # on all three backends precisely so this is answerable.
  #
  # `present` and `kind: "dir"` are both load-bearing. A tombstoned `.git` is not a working tree:
  # without the scope, deleting a repository would freeze its former folder against
  # Project::Intake's sweep forever. A `.git` file is a `gitdir:` pointer that nothing here reads.
  #
  # Memoized on the parent, not the node: Project::Intake sweeps every file at a project folder's
  # root through this, and the instance lives for one sweep or one request.
  class WorkingTree
    # A cap on the ancestor walk: `parent_node_id` has no foreign key, so a cycle is representable and
    # an uncapped walk would loop forever in a request.
    MAX_ANCESTOR_WALK = 64

    def initialize(user)
      @user = user
      @roots = {}
    end

    # The repository root node for `node`, or nil. A node that is the marker resolves to its parent, so
    # this answers for every node in a repository.
    def root_for(node)
      parent_id = node.parent_node_id
      return nil if parent_id.nil?
      return @roots[parent_id] if @roots.key?(parent_id)

      @roots[parent_id] = walk_for_root(parent_id)
    end

    def in_working_tree?(node) = !root_for(node).nil?

    private

    def walk_for_root(parent_id)
      id = parent_id
      MAX_ANCESTOR_WALK.times do
        break if id.nil?

        if @user.nodes.present.exists?(parent_node_id: id, kind: "dir",
                                       name: Library::RepoMetadata::DIR_NAME)
          return @user.nodes.present.find_by(node_id: id)
        end

        id = @user.nodes.where(node_id: id).pick(:parent_node_id)
      end
      nil
    end
  end
end
