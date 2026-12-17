# "Is this file public": `#permits?`, its batched twin `.permitted_cover_ids`, the rule both ask
# (`.claimed?`), and the file route's `#deliverable!`. One definition, reached through
# Project::Publication by every caller (CLAUDE.md §14d).
module Project::Publication::Permission
  extend ActiveSupport::Concern

  # Which of `page_nodes` are visible entries, in one query for the whole page, so a BOM asking
  # `permits?` per line does not cost a query per line.
  #
  # A cache, not a second authority: it asks the same `visible_entries` scope over ids the page
  # already holds, and any other node still asks for itself, which keeps `deliverable!` right for
  # a file past FILE_CAP. The file route never loads `page_nodes`, so a download still costs one
  # existence check.
  def visible_page_ids
    @visible_page_ids ||= owner.nodes.visible_entries.where(node_id: page_nodes.keys).pluck(:node_id).to_set
  end

  # The one permission check: a live, visible file node that descends from the project folder or
  # is attached to the project or one of its entries. Directories, tombstones, dot-files and OS
  # clutter never deliver; `Node.visible_entries` keeps a `.env` beside the models from being a
  # public download.
  #
  # `listing.available?` (the `tree.dir?` check in `.claimed?`) gates the ancestry arm and only
  # that. A project with no live folder still owns its attachments, so the attachment arm answers
  # regardless. The gate must stay: `ancestors_of` ends every resolvable chain with nil (the
  # library root), so with a nil `folder_node_id` an ungated ancestry match would permit every file
  # in the owner's library. The `.compact` in `.claimed?` guards the same hole a second time.
  #
  # Nothing beneath a `.git` marker delivers: attached or not, and whether or not the project has
  # a live folder. `.claimed?` refuses it before either arm is asked. The listing never descends
  # into one, but the tree indexes every live dir, and on chunk_remote the catalog mirrors whatever
  # a client synced, so `.git/config` would otherwise pass. This is the one door that must not
  # depend on share/s3 never indexing those keys.
  def permits?(node)
    return false unless node && node.kind == "file" && !node.deleted
    return false unless visible_entry?(node)

    self.class.claimed?(node, tree:, folder_node_id: project.folder_node_id, attached: attached_ids)
  end

  class_methods do
    # The folder-or-attached rule, written once, for `permits?` (one node) and
    # `permitted_cover_ids` (one cover per project across a page). A second spelling is how a
    # cover refused on the project page came to render on /u/:handle.
    #
    # The `.git` refusal comes first and outside the folder check, so it binds the attachment arm
    # too: an attachment is the project's by its row wherever the file sits, and a project with no
    # live folder must not be the case that serves `.git/config`.
    #
    # For the folder arm, the parent itself first, then its ancestors: `ancestors_of` may or may
    # not include its argument. `Array(...)` because `ancestors_of` answers plain nil for a broken
    # chain. The folder arm applies only when the tree knows the project's folder; otherwise only
    # attachments count.
    def claimed?(node, tree:, folder_node_id:, attached:)
      return false if beneath_repo_metadata?(node, tree)

      if folder_node_id && tree.dir?(folder_node_id)
        lineage = [ node.parent_node_id, *Array(tree.ancestors_of(node.parent_node_id)) ].compact.uniq
        return true if lineage.include?(folder_node_id)
      end

      attached.include?(node.node_id)
    end

    # Every project's permitted cover on one owner's page, in a constant number of queries (one
    # Publication per card would grow with the projects). Returns `project.id => node_id` for the
    # covers `claimed?` admits; an absent key renders the placeholder, never the picture.
    #
    # Permitted, not shown: this does not read the layout, knowingly. A cover under a hidden folder
    # still shows on the card while the project page's hero refuses it; that is left for the owner
    # to decide. The fix would be one `next if` asking `.depth_one_dir` of the cover's parent and the
    # project's `panel_layout` whether that key is hidden, at no extra query.
    def permitted_cover_ids(owner, projects)
      wanted = projects.filter_map { |p| [ p.id, p.cover_node_id ] if p.cover_node_id }.to_h
      return {} if wanted.empty?

      ids = wanted.values.uniq
      nodes = owner.nodes.present.where(node_id: ids, kind: "file").index_by(&:node_id)
      visible = owner.nodes.visible_entries.where(node_id: ids).pluck(:node_id).to_set
      tree = Library::Tree.new(owner)
      attached = Hash.new { |h, k| h[k] = Set.new }
      FileAttachment.where(user: owner, attachable_type: "Project", attachable_id: wanted.keys, node_id: ids)
                           .pluck(:attachable_id, :node_id).each { |pid, nid| attached[pid] << nid }
      entry_project = BuildLogEntry.where(project_id: wanted.keys).pluck(:id, :project_id).to_h
      FileAttachment.where(user: owner, attachable_type: "BuildLogEntry", attachable_id: entry_project.keys, node_id: ids)
                           .pluck(:attachable_id, :node_id).each { |eid, nid| attached[entry_project[eid]] << nid }

      projects.each_with_object({}) do |project, out|
        node = nodes[wanted[project.id]]
        next unless node && visible.include?(node.node_id)

        out[project.id] = node.node_id if claimed?(node, tree:, folder_node_id: project.folder_node_id,
                                                         attached: attached[project.id])
      end
    end

    private

    # Is any directory above this file a repository's `.git`? It walks the parent pointers itself
    # and does not ask `ancestors_of`, which answers nil for a chain broken anywhere above: a
    # marker below the break must still refuse. The seen-set stops a parent cycle.
    def beneath_repo_metadata?(node, tree)
      seen = Set.new
      current = node.parent_node_id
      while current && seen.add?(current)
        return true if tree.name_of(current) == Library::RepoMetadata::DIR_NAME

        current = tree.parent_of(current)
      end
      false
    end
  end

  # The file route's whole authorization: resolve in the owner's library, then ask `permits?`.
  # A refusal and a nonexistent node are the same answer on purpose: a visitor must not be able to
  # tell "this project has a private file with that id" from "no such file".
  def deliverable!(node_id)
    node = owner.nodes.find_by(node_id:)
    raise ActiveRecord::RecordNotFound unless permits?(node)

    node
  end

  private

  # `visible_entries` for one node, from the page's primed set when it is a page node, else its own
  # one-row query. `@page_nodes`, not `page_nodes`, on purpose: the ivar asks "has the page loaded
  # these?" without loading them, which keeps the file route at one query.
  def visible_entry?(node)
    return visible_page_ids.include?(node.node_id) if @page_nodes&.key?(node.node_id)

    owner.nodes.visible_entries.where(node_id: node.node_id).exists?
  end

  # Every node attached to the project or one of its build-log entries, in two queries however many
  # entries there are (the second is a subselect).
  def attached_ids
    @attached_ids ||= (project.file_attachments.pluck(:node_id) +
                       FileAttachment.where(user: owner, attachable_type: "BuildLogEntry",
                                                   attachable_id: project.build_log_entries.select(:id)).pluck(:node_id)).to_set
  end
end
