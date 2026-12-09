# The repository lookups the three history doors share (the list, one commit's bytes, restore), so
# they cannot disagree about which repository a file is in or what git calls it
# (docs/invariants/git-editing.md).
module FileHistory
  extend ActiveSupport::Concern

  private

  def repo_context!
    node = current_user.nodes.present.find_by!(node_id: params[:id])
    [ node, Library::WorkingTree.new(current_user).root_for(node) ]
  end

  # [Git::History, nil, nil] for a repository this deployment can read, or [nil, code, sentence]
  # saying why not. The panel branches on the code and shows the sentence.
  #
  # The capability is asked for its own code, so the panel can tell "never" from "busy right now".
  # It is a live path: chunk_remote mirrors `.git` into the catalog (§14b), so `root` is non-nil there.
  #
  # The refusal check must come before `Git::History.new`, whose constructor resolves the port's
  # `absolute_path`; only FileLayer::Share has one, so the wrong order is a 500. The refusal is the
  # commit box's own, whole: lock files and half-finished merges included, because the page's first
  # affordance can overwrite a working tree.
  def open_history(root)
    return [ nil, "no_repo", "This file is not inside a git repository." ] if root.nil?

    unless FileLayer.current.capabilities.local_worktree?
      return [ nil, "no_worktree", "History needs a library on a local filesystem." ]
    end

    local = Git::LocalRepo.open(current_user, root)
    return [ nil, "unavailable", local.refusal ] if local.refusal

    [ Git::History.new(local), nil, nil ]
  end

  # The path git knows this file by, derived from the catalog like RepoCommitsController#reconcile,
  # never rebuilt from names. Library::Tree indexes directories only, so ask about the parent and
  # append the name.
  #
  # nil for a broken ancestor chain. Without the guard the path would collapse to "/name", which
  # becomes a plausible path at the repository root, and git would answer about a different file.
  def repo_relative_path(node, root)
    tree = current_user.library_tree
    parent = tree.path_for(node.parent_node_id)
    root_path = tree.path_for(root.node_id)
    return nil if parent.nil? || root_path.nil?

    full = "#{parent}/#{node.name}"
    full.start_with?("#{root_path}/") ? full.delete_prefix("#{root_path}/") : nil
  end
end
