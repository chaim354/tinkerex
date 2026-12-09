# "IS THIS FILE PUBLIC" — `#permits?`, its batched twin `.permitted_cover_ids`, the rule both ask
# (`.claimed?`), and the file route's `#deliverable!`. One definition, reached through
# Project::Publication by every caller (CLAUDE.md §14d). Moved out of
# app/models/project/publication.rb verbatim.
module Project::Publication::Permission
  extend ActiveSupport::Concern

  # WHICH OF `page_nodes` ARE VISIBLE ENTRIES, IN ONE QUERY FOR THE WHOLE PAGE.
  # `public/projects/_bom` asks `permits?` for every design-file line — that is how it chooses
  # between a link and plain text — and each of those nodes came from `page_nodes`, so the
  # per-node `exists?` in `visible_entry?` below was one query PER LINE: measured at 18 queries
  # for the small seed against 22 for the large one, exactly the four extra file lines
  # (test/integration/web/page_query_budget_test.rb, "public projects#show").
  #
  # A CACHE, NOT A SECOND AUTHORITY. It asks the SAME `owner.nodes.visible_entries` scope, over
  # ids this page already holds, and a node outside that population still asks for itself — which
  # is what keeps `deliverable!` right for a file past FILE_CAP that is deliberately not on the
  # page. The file route never reaches this: nothing on it loads `page_nodes`, so a download still
  # costs the single existence check it always did rather than the build log and the BOM as well.
  def visible_page_ids
    @visible_page_ids ||= owner.nodes.visible_entries.where(node_id: page_nodes.keys).pluck(:node_id).to_set
  end

  # THE ONE PERMISSION CHECK. A live, visible FILE node that either descends from the project
  # folder or is attached to the project / one of its entries. Directories, tombstones, dot-files
  # and OS clutter never deliver — `Node.visible_entries` is the display rule the folder listing
  # already applies, asked here so a `.env` sitting beside the models is not a public download.
  #
  # `Array(...)` AROUND `ancestors_of`: it answers an array ENDING IN nil for a resolvable chain
  # and plain `nil` for a broken one, so an unguarded `#include?` is a NoMethodError on exactly
  # the row a corrupt catalog produces. A nil `parent_node_id` (a node at the library root) walks
  # to `[nil]` and correctly matches no folder.
  #
  # `listing.available?` GATES THE TWO ANCESTRY ARMS AND ONLY THOSE. A project with no folder
  # (`folder_node_id` is nullable and publishing requires only a handle) or whose folder was
  # deleted still owns its attachments — an entry photo living elsewhere in the library is the
  # project's by the attachment row, and the page renders it — so the attachment arm answers
  # regardless. The gate must stay on the ancestry arms: `Array(ancestors_of(x)).include?(nil)`
  # is TRUE for every resolvable chain, so with a nil `folder_node_id` an ungated ancestry arm
  # would permit EVERY file in the owner's library (probed by S3-4's review, not reasoned).
  #
  # NOTHING BENEATH A `.git` MARKER DELIVERS. The listing never descends into one, but this walk
  # is the Library::Tree's, which indexes every live dir — and on chunk_remote the catalog mirrors
  # whatever a client synced, so `.git/config` has a plain name, sits under the folder, and would
  # pass both checks above. Share and s3 never index those keys; this is the one door that must
  # not depend on that.
  def permits?(node)
    return false unless node && node.kind == "file" && !node.deleted
    return false unless visible_entry?(node)

    self.class.claimed?(node, tree:, folder_node_id: project.folder_node_id, attached: attached_ids)
  end

  class_methods do
    # THE FOLDER-OR-ATTACHED RULE, WRITTEN ONCE, for `permits?` (one node against this project) and
    # for `permitted_cover_ids` (one cover per project across a whole page). Stage 4, S4-5's review
    # found the two surfaces disagreeing: the project page's hero asked `permits?` and refused a
    # cover chosen from outside the folder, while /u/:handle's card asked nobody and rendered it. A
    # second spelling of this rule is how that happens again.
    #
    # The parent itself first, then its ancestors: `ancestors_of` may or may not include its
    # argument, and a file DIRECTLY inside `.git/` must fail the name check either way. The folder
    # arm applies only when the project HAS a folder the tree knows (`Project::FolderListing#available?`
    # is the same two checks); a project with none falls to its attachments alone.
    def claimed?(node, tree:, folder_node_id:, attached:)
      if folder_node_id && tree.dir?(folder_node_id)
        lineage = [ node.parent_node_id, *Array(tree.ancestors_of(node.parent_node_id)) ].compact.uniq
        return false if lineage.any? { |id| tree.name_of(id) == Library::RepoMetadata::DIR_NAME }
        return true if lineage.include?(folder_node_id)
      end

      attached.include?(node.node_id)
    end

    # EVERY PROJECT'S PERMITTED COVER ON ONE OWNER'S PAGE, IN A CONSTANT NUMBER OF QUERIES. One
    # Project::Publication per card would ask `cover_node` at a tree, a listing and two attachment queries
    # PER PROJECT — the growth /u/:handle's budget forbids — so the page asks once: the cover nodes
    # in one query, their visibility in one, one tree for the owner, and the attachments of every
    # project and every build-log entry in two more (the entry query runs even when there are no
    # entries, so the count is the same for a maker with one project and one with fifty). Returns
    # `project.id => node_id` for the covers `claimed?` admits, and nothing for the rest — the view
    # renders the placeholder for an absent key, never the picture.
    #
    # PERMITTED, NOT SHOWN: THIS DOES NOT READ THE LAYOUT, AND THAT IS KNOWN (2026-10-19, F-S14-1). A
    # cover under a folder the maker hid still shows on this card, while the project page's hero
    # (`#cover_node`, which asks `#shown?`) refuses it. Closing that changes an existing surface, so
    # it is left for the owner to decide, and this change's arc records the question. The fix is one
    # `next if` here: ask `.depth_one_dir` of the cover's parent, then ask the project's own
    # `panel_layout(folders:)`, built over that one folder, whether its key is hidden. Both inputs
    # are already in hand, so it adds no query.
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
  end

  # The file route's whole authorization: resolve in the OWNER's library, then ask `permits?`.
  # A refusal and a nonexistent node are the SAME answer on purpose — a public visitor must not
  # be able to tell "this project has a private file with that id" from "no such file".
  def deliverable!(node_id)
    node = owner.nodes.find_by(node_id:)
    raise ActiveRecord::RecordNotFound unless permits?(node)

    node
  end

  private

  # `visible_entries` for ONE node — from the page's primed set when it is one of the page's own
  # nodes, and from its own one-row query otherwise. `@page_nodes` rather than `page_nodes`
  # deliberately: reading the ivar asks "has the page already loaded these?" WITHOUT loading them,
  # which is what keeps the file route at one query (see `visible_page_ids`).
  def visible_entry?(node)
    return visible_page_ids.include?(node.node_id) if @page_nodes&.key?(node.node_id)

    owner.nodes.visible_entries.where(node_id: node.node_id).exists?
  end

  # Every node attached to the project itself or to one of its build-log entries, in TWO queries
  # regardless of how many entries there are — never one per entry. The second is expressed as a
  # subselect on the entries rather than loading their ids, so it stays one statement.
  def attached_ids
    @attached_ids ||= (project.file_attachments.pluck(:node_id) +
                       FileAttachment.where(user: owner, attachable_type: "BuildLogEntry",
                                                   attachable_id: project.build_log_entries.select(:id)).pluck(:node_id)).to_set
  end
end
