# What the "attach a file" picker says about each result: where the file is, and whether
# attaching it will also move it into the project's folder.
#
# The move is predicted from Project::Attacher's own rules (`:model_bundle`, `:attached_elsewhere`,
# `:in_working_tree`, already in the folder), each asked once for the whole page rather than
# #refusal_for per row, so the page costs a handful of queries whatever it lists. It is a
# prediction: Project::Attacher decides at the click, and a name collision there still gets its
# own prompt.
#
# Reads only; never attaches, moves or creates anything, and never calls the port.
class Project::AttachPicker
  Row = Data.define(:node, :folder, :moves)

  def self.rows(project:, nodes:)
    return [] if nodes.empty?

    user = project.user
    # Another user's node gets no row: its id means nothing in this project's library
    # (Project::Attacher#same_owner! holds the argument).
    stray = nodes.find { |node| node.user_id != user.id }
    raise FileLayer::NotFound, "Node #{stray.id} is not in this project's library" if stray

    ids = nodes.map(&:node_id)
    tree = Library::Tree.new(user)
    bundled = Project::Attacher.owners_by_node(user, ids)
    elsewhere = user.file_attachments.where(attachable_type: "Project", node_id: ids)
                    .where.not(attachable_id: project.id).distinct.pluck(:node_id).to_set
    repo_roots = user.nodes.present.where(kind: "dir", name: Library::RepoMetadata::DIR_NAME)
                     .pluck(:parent_node_id).to_set
    folder_id = project.folder_node_id.presence
    # A folder named but no longer a live dir is in the trash, so the attach moves nothing
    # (Attacher#move's `:unavailable`). A project with no folder yet gets one minted on the first
    # attach, so its files do move.
    folder_gone = folder_id && !tree.dir?(folder_id)

    nodes.map do |node|
      chain = tree.ancestors_of(node.parent_node_id).to_a.compact
      in_repo = ([ node.parent_node_id ] + chain).any? { |id| repo_roots.include?(id) }
      moves = !folder_gone && !bundled.key?(node.node_id) && !elsewhere.include?(node.node_id) && !in_repo &&
              (folder_id.nil? || node.parent_node_id != folder_id)
      Row.new(node:, folder: node.parent_node_id ? tree.path_for(node.parent_node_id) : nil, moves:)
    end
  end
end
