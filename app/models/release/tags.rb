# The release composer's tag picker, as data: [[dir name, dir node_id, [tag names]]] for every
# readable working tree nested in the project's folder, or [] where the library is not a local
# folder (asked of the capability, never an adapter class; docs/invariants/git-editing.md).
# Elsewhere the composer takes a tag as free text and the snapshot records it unverified.
#
# `.for` is for a caller with no repository cards in hand (a refused release re-rendering its
# composer): it walks the listing for nested working trees (not the folder's own root) and fetches
# their nodes in one batched query. `.among` is for one that has already collected both
# (Project::Hub), so the two offer the same tags by construction.
#
# Rescued per repository, not around the loop: one unreadable working tree costs only its own
# tags. `refusal` is asked before rugged, as every caller of Git::LocalRepo must (a locked
# repository is refused rather than opened).
class Release::Tags
  def self.for(user:, listing:, capabilities:)
    return [] unless capabilities.local_worktree?

    dirs = repo_dirs(listing.tree)
    return [] if dirs.empty?

    among(dirs, user.nodes.present.where(node_id: dirs.map(&:node_id), kind: "dir").index_by(&:node_id))
  end

  # The same answer over repo Dirs and their { node_id => Node } already in hand. A repository with
  # no tags, or with no live node, is dropped.
  def self.among(dirs, roots)
    dirs.filter_map do |dir|
      root = roots[dir.node_id]
      next if root.nil?

      tags = begin
        local = Git::LocalRepo.open(root)
        local.refusal ? [] : local.tags.map(&:name)
      rescue StandardError => e
        Rails.logger.warn("[releases] tags unreadable for #{dir.name}: #{e.class} #{e.message}")
        []
      end
      tags.any? ? [ dir.name, dir.node_id, tags ] : nil
    end
  end

  def self.repo_dirs(dirs) = dirs.flat_map { |d| (d.repo? ? [ d ] : []) + repo_dirs(d.children) }
  private_class_method :repo_dirs
end
