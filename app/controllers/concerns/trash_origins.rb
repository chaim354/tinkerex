# The Trash page's origin lookup and its rescues, shared by TrashController#index (which draws each
# row's origin) and Trash::RestoresController#create (whose refusal re-derives the same answer).
module TrashOrigins
  extend ActiveSupport::Concern

  included do
    # "No such node" and "not in the trash" are one condition to the user: neither is actionable and
    # neither means the restore happened.
    rescue_from ActiveRecord::RecordNotFound, FileLayer::NotFound do
      redirect_to trash_index_path, alert: "Couldn't restore that item."
    end

    # UnsupportedOperation covers two conditions: an occupied destination, which gets the plain
    # message, and an orphaned restore (its folder was deleted too, §14a), where "restore the folder
    # first" is advice the user can act on.
    #
    # They are told apart by asking the catalog, never by e.message: the remote message is the sync
    # server's machine code echoed verbatim, and matching on wording couples a flash to text another
    # repo can change. The catalog is populated the same way on every backend.
    rescue_from FileLayer::UnsupportedOperation do
      redirect_to trash_index_path, alert: restore_refusal_message
    end

    # Kept apart from the alerts above: an unmounted NAS or a credentials blip must never read as
    # "your file is gone". Retryable.
    rescue_from FileLayer::FetchError do
      redirect_to trash_index_path, alert: "Couldn't reach your library. Try again."
    end
  end

  # Where a trashed row came from, and what has to come back before it can. `path` is the folder's
  # library path ("" for the root) while that folder's chain is live. `restore_first` is nil for
  # none, the folder's name, or :missing when the folder's row is gone altogether.
  #
  # One answer, read by both the row and the refusal, so they cannot send the maker to different
  # folders.
  Origin = Data.define(:parent_node_id, :path, :restore_first)

  private

  # At most four queries for the whole list, never a walk per row. `current_user.nodes` is what every
  # backend's `trashed` reads, chunk_remote's mirror included.
  def origins_for(entries)
    listed = entries.to_set(&:node_id)
    rows = current_user.nodes.where(node_id: listed.to_a).pluck(:node_id, :parent_node_id, :trash_root_node_id)
    tree = current_user.library_tree
    paths = rows.to_h { |id, parent, _root| [ id, tree.path_for(parent) ] }
    stuck = rows.select { |id, parent, _root| parent && paths[id].nil? }
    parents = pluck_by_id(current_user.nodes, stuck.map { |_id, parent, _root| parent }, :name, :trash_root_node_id)
    named = stuck.flat_map { |_id, parent, root| [ root, parents.dig(parent, 1) ] }
    entries_in_trash = pluck_by_id(current_user.nodes.trash_entry_roots, named, :name)

    rows.to_h do |id, parent, root|
      first = restore_first(id, parent, root, parents, entries_in_trash, listed) if parent && paths[id].nil?
      [ id, Origin.new(parent_node_id: parent, path: paths[id], restore_first: first) ]
    end
  end

  def pluck_by_id(scope, ids, *columns)
    ids = ids.compact.uniq
    ids.empty? ? {} : scope.where(node_id: ids).pluck(:node_id, *columns).to_h { |id, *rest| [ id, rest ] }
  end

  # The folder whose delete took this row, where the catalog records one (share and s3 write
  # `trash_root_node_id`): the row's own entry, else its parent's, and only one still in the trash.
  # Failing that, the parent itself, but only when it is in this same list: chunk_remote's mirror
  # writes no entry, so it names the parent, which is what its server checks.
  def restore_first(id, parent, own_entry, parents, entries_in_trash, listed)
    name, parents_entry = parents[parent]
    entry = [ own_entry, parents_entry ].compact.without(id).find { |root| entries_in_trash.key?(root) }
    return entries_in_trash[entry].first if entry
    return :missing if name.nil?

    name if listed.include?(parent)
  end

  # Re-derives the orphan condition from the same lookup the page drew the row with, so the two give
  # the same advice. Root-level, unknown and live-folder cases (an occupied destination lands here)
  # get the plain message, because naming a folder would be wrong advice for them.
  def restore_refusal_message
    first = origins_for(FileLayer.current.trashed(current_user))[params[:id]]&.restore_first
    return "Couldn't restore that item." if first.nil?

    "That file's folder was deleted too. Restore #{first == :missing ? "the folder" : first.inspect} " \
      "first, and its contents come back with it."
  end
end
