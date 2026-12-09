# Review pending edits in one repository, then commit the selected paths. Session-authed web
# controller, never the v1 API (§14d).
#
# The repo_edits table is a hint, not an authority. Every pending row is re-asked of git: the path
# is recomputed from the catalog, the row is dropped if the node is gone, has left this repository
# or now matches HEAD, and it is listed but not committable when .gitignore covers it.
class RepoCommitsController < ApplicationController
  include LoadsLocalRepo

  # What the box offers, built once per request by #reconcile and read by both actions: three groups
  # of LocalRepo::Row, the pending rows' node ids, the repo_edits rows to drop, and how many changed
  # paths the cap left out.
  #
  # `offered_paths` is #create's authority, derived from the same rows the page renders. Never
  # compute it a second time: a second definition of "what the page offered" can disagree.
  Staging = Data.define(:pending, :other, :clutter, :pending_node_ids, :dropped, :truncated_count) do
    def offered_paths = (pending + other + clutter).select(&:committable?).map(&:path)
  end

  # Three groups, and only the first is pre-checked: the edits this app wrote. Everything else git
  # sees (other changes, OS clutter) is offered unchecked, so the maker's other work is never
  # committed by default. Do not pre-check the wider groups (docs/invariants/git-editing.md). The
  # `checked:` values live in the view.
  #
  # Clutter is split by `Library::OsClutter.ignore?`, never a local list of names (§14b).
  def show
    @staging = reconcile
    RepoEdit.where(user: current_user, node_id: @staging.dropped).delete_all if @staging.dropped.any?

    wider = @staging.other + @staging.clutter
    @diff_node_ids = @staging.pending_node_ids.merge(catalog_node_ids(wider.map(&:path)))
    @head = @local.unborn? ? nil : @local.rugged.head.target_id
  end

  # The posted `paths` are intersected with `offered_paths` (the committable rows of all three
  # groups), recomputed here rather than trusted from the form: the client must not tell the server
  # what it may commit.
  def create
    staging = reconcile
    paths = Array(params[:paths]) & staging.offered_paths

    Git::CommitPaths.new(@local).call(paths:, message: params[:message].to_s,
                                             expected_head: params[:expected_head].presence)
    RepoEdit.where(user: current_user, node_id: staging.pending_node_ids.slice(*paths).values).delete_all
    redirect_to repo_commit_path(@root.node_id), notice: "Committed #{paths.size} file(s)."
  rescue Git::CommitPaths::RefMoved
    redirect_to repo_commit_path(@root.node_id),
                alert: "Another commit landed while you were reviewing. Here is the current state."
  rescue Git::CommitPaths::NothingToCommit
    redirect_to repo_commit_path(@root.node_id), alert: "Nothing selected."
  end

  private

  # The staging, built once per request. Every row is a content read against HEAD's blob, so each
  # path is read once: a pending path git status lists takes its row from full_status, and only the
  # rest are asked about by name. A pending row and its status twin are one read, never two that
  # can disagree.
  #
  # A pending row is dropped when the catalog no longer places its node in this repository, or when
  # git has nothing to commit for it (:unchanged or :missing). The other two groups are every listed
  # row not kept as pending, split by Library::OsClutter.
  def reconcile
    @staging ||= begin
      node_ids, gone = pending_paths
      full   = @local.full_status
      listed = full.rows.index_by(&:path)
      asked  = @local.status_for(node_ids.keys - listed.keys)

      pending, stale = node_ids.keys.map { |rel| listed[rel] || asked.fetch(rel) }
                                    .partition { |row| row.state != :unchanged && row.state != :missing }
      kept = pending.map(&:path).to_set
      clutter, other = full.rows.reject { |row| kept.include?(row.path) }
                                .partition { |row| Library::OsClutter.ignore?(row.path) }

      Staging.new(pending:, other:, clutter:, pending_node_ids: node_ids.slice(*kept),
                  dropped: gone + stale.map { |row| node_ids.fetch(row.path) },
                  truncated_count: full.truncated_count)
    end
  end

  # Returns [rel => node_id, node_ids_to_drop] for this repository's pending rows. The path comes
  # from the catalog every time; the table stores none, so it cannot go stale after a move.
  #
  # `Library::Tree` indexes directories only, so the path is the parent's plus the file's name;
  # asking the tree for the file's own id would drop every row. A gone or tombstoned node is dropped.
  def pending_paths
    root_path = repo_root_path
    pending = RepoEdit.pending_for(current_user, @root.node_id).to_a
    nodes = current_user.nodes.present.where(node_id: pending.map(&:node_id)).index_by(&:node_id)

    by_path, gone = {}, []
    pending.each do |row|
      full = full_path_for(nodes[row.node_id])
      rel  = full && root_path && full.start_with?("#{root_path}/") ? full.delete_prefix("#{root_path}/") : nil
      next gone << row.node_id if rel.nil?

      by_path[rel] = row.node_id
    end
    [ by_path, gone ]
  end

  def full_path_for(node)
    return nil if node.nil?

    parent = tree.path_for(node.parent_node_id)
    parent.blank? ? nil : "#{parent}/#{node.name}"
  end

  # One tree and one root path per request: the tree costs a pluck of every live dir, and #show
  # asks it twice.
  def tree = @tree ||= current_user.library_tree

  def repo_root_path = @repo_root_path ||= tree.path_for(@root.node_id)

  # The live catalog node for each repo-relative path, so the browser can fetch the working-tree
  # side of the diff. One query for the page, whatever the number of rows.
  #
  # A path with no node is normal (the scan skips OS clutter, a deleted path is tombstoned). Those
  # rows are still listed and committable; they just mount no diff.
  def catalog_node_ids(rels)
    return {} if rels.empty? || repo_root_path.blank?

    dir_ids = tree.dir_ids.each_with_object({}) do |id, out|
      path = tree.path_for(id)
      out[path] = id if path
    end
    wanted = rels.to_h do |rel|
      dir = File.dirname(rel)
      [ rel, [ dir_ids[dir == "." ? repo_root_path : "#{repo_root_path}/#{dir}"], File.basename(rel) ] ]
    end
    lookup_nodes(wanted)
  end

  def lookup_nodes(wanted)
    keys = wanted.values.reject { |parent_id, _| parent_id.nil? }
    return {} if keys.empty?

    found = current_user.nodes.present
                        .where(kind: "file", parent_node_id: keys.map(&:first).uniq,
                               name: keys.map(&:last).uniq)
                        .pluck(:parent_node_id, :name, :node_id)
                        .to_h { |parent_id, name, id| [ [ parent_id, name ], id ] }
    wanted.filter_map { |rel, key| [ rel, found[key] ] if found[key] }.to_h
  end
end
