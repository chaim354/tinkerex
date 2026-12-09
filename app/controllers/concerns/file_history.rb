# --- History and restore (tinkerex#178) -----------------------------------------------------
#
# The repository lookups the three history doors share — Files::HistoriesController (the list),
# Files::RevisionsController (one commit's bytes) and Files::RestoresController (put them back) —
# so the three cannot disagree about which repository a file is in or what git calls it.
module FileHistory
  extend ActiveSupport::Concern

  private

  def repo_context!
    node = current_user.nodes.present.find_by!(node_id: params[:id])
    [ node, Library::WorkingTree.new(current_user).root_for(node) ]
  end

  # [Maker::Git::History, nil, nil] for a repository this deployment can read, or
  # [nil, code, sentence] saying why not. The code is what the panel branches on; the sentence is
  # what it shows.
  #
  # THE CAPABILITY IS ASKED FOR ITS OWN CODE, not for safety: `LocalRepo#refusal` below asks it
  # first too and would answer anyway. The panel needs to tell "this deployment holds no working
  # tree" (nothing to offer, ever) from "this repository is busy right now" (come back), and one
  # sentence cannot say both. chunk_remote MIRRORS a repository's `.git` directory into the catalog
  # (§14b), so `root` is non-nil there and this is a live path rather than a hypothetical.
  #
  # THE ORDER OF THE LAST TWO LINES IS THE ONE THAT MATTERS. `Maker::Git::History.new` dereferences
  # `local.rugged` in its constructor, which resolves the port's `absolute_path` -- and
  # FileLayer::Share is the only adapter that has one, so constructing it before the refusal check
  # is a NoMethodError 500 rather than a refusal.
  #
  # THE REFUSAL IS THE COMMIT BOX'S OWN rather than a second opinion about one repository (§14a:
  # one condition, one answer). It is also what turns a `.git` row over a directory git cannot open
  # into a sentence instead of an unrescued Rugged error -- and it is deliberately the WHOLE
  # refusal, lock files and half-finished merges included: a page whose first affordance overwrites
  # a working tree mid-rebase is not one this app should render, however readable the history
  # behind it happens to be.
  def open_history(root)
    return [ nil, "no_repo", "This file is not inside a git repository." ] if root.nil?

    unless FileLayer.current.capabilities.local_worktree?
      return [ nil, "no_worktree", "History needs a library on a local filesystem." ]
    end

    local = Maker::Git::LocalRepo.open(current_user, root)
    return [ nil, "unavailable", local.refusal ] if local.refusal

    [ Maker::Git::History.new(local), nil, nil ]
  end

  # The path git knows this file by. DERIVED FROM THE CATALOG, never rebuilt from names: it is the
  # same source RepoCommitsController#reconcile resolves against, so the history panel and the
  # commit box cannot disagree about what a file is called.
  #
  # `Maker::LibraryTree` INDEXES DIRECTORIES ONLY, so the tree is asked about the PARENT and the
  # file's own name is appended -- asking it about the file's own node_id answers nil for every
  # file in the library.
  #
  # NIL IS AN ANSWER, NOT A CRASH. `path_for` answers nil for a broken ancestor chain (a tombstoned
  # intermediate directory), which Library::WorkingTree's own walk does not refuse; without the
  # guard the interpolation below builds "/name", `delete_prefix("/")` turns it into a
  # plausible-looking path at the repository ROOT, and git answers about a different file.
  def repo_relative_path(node, root)
    tree = Maker::LibraryTree.new(current_user)
    parent = tree.path_for(node.parent_node_id)
    root_path = tree.path_for(root.node_id)
    return nil if parent.nil? || root_path.nil?

    full = "#{parent}/#{node.name}"
    full.start_with?("#{root_path}/") ? full.delete_prefix("#{root_path}/") : nil
  end
end
