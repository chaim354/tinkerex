# THE TRASH PAGE'S ORIGIN LOOKUP AND ITS RESCUES, shared by the two controllers that serve it:
# TrashController (#index, which draws each row's origin) and Trash::RestoresController (#create,
# whose refusal message re-derives the same answer).
module TrashOrigins
  extend ActiveSupport::Concern

  included do
    # Deliberately the same shape as FilesController's, and the same argument: from the browser's
    # side "no such node" and "not in the trash" are one condition — the user cannot act on the
    # difference, and neither means the restore happened. The message promises nothing it cannot
    # keep.
    #
    # UnsupportedOperation USED TO SHARE THIS FLATTENING AND NO LONGER DOES — see the rescue below.
    # It was here because an occupied-destination clobber ("something is already at that path") is
    # the SAME kind of condition as the two above: the user cannot act on the difference, and
    # `undelete` raised NotFound for it until the clobber fix moved the class, so leaving it out
    # made an ordinary "something is at that path now" restore a 500 rather than the alert this line
    # was written to give it (caught by s3_write_test.rb, not by reading). That case still gets this
    # flattened message — it moved, not disappeared.
    rescue_from ActiveRecord::RecordNotFound, FileLayer::NotFound do
      redirect_to trash_index_path, alert: "Couldn't restore that item."
    end

    # SPLIT OUT OF THE RESCUE ABOVE BECAUSE UnsupportedOperation NOW NAMES TWO CONDITIONS AND ONLY
    # ONE OF THEM FITS "the user cannot act on the difference." The occupied-destination clobber
    # (still true, see above) genuinely has nothing more to say than "it failed." The orphaned
    # restore does: since the reversal recorded in CLAUDE.md 14a, restoring a node whose own FOLDER
    # was tombstoned by the same cascading delete raises this rather than scattering the node to the
    # root — and "restore the folder first" is something a person reading a flash message can
    # actually go and do, unlike any of the other conditions this controller rescues.
    #
    # NOT TOLD APART BY e.message, WHICH IS WHY THIS DOES NOT MAP e.message THE WAY FilesController
    # DOES FOR ITS OWN UnsupportedOperation. FileLayer::Chunk raises a hand-written sentence for the
    # orphan case; FileLayer::ChunkRemote's message is the WIRE's own "<path>: parent_deleted"
    # (Transport#interpret echoes the server's JSON `error` field verbatim, and that field is a
    # machine code, not prose meant for a screen — CLAUDE.md 14c's "branch on the code, never the
    # prose" rule, one door over). Pattern-matching either shape here would couple a web flash
    # message to wording a gem or a standalone server can reword without this file ever noticing.
    # So `restore_refusal_message` asks the CATALOG instead — `current_user.nodes`, which every
    # backend populates identically — the same question `Sync::Trash.parent_deleted?` answers
    # server-side: is the tombstoned node's own parent ALSO gone? That is correct regardless of
    # which backend, or which of the two conditions, actually raised.
    rescue_from FileLayer::UnsupportedOperation do
      redirect_to trash_index_path, alert: restore_refusal_message
    end

    # NOT the alert above, and the distinction is the port's most consequential one: an unmounted
    # NAS or a credentials blip must never read as "your file is permanently gone". Retryable.
    rescue_from FileLayer::FetchError do
      redirect_to trash_index_path, alert: "Couldn't reach your library. Try again."
    end
  end

  # WHERE A TRASHED ROW CAME FROM, AND WHAT HAS TO COME BACK BEFORE IT CAN. `path` is the folder's
  # library path ("" for the library root) while that folder's chain is live. `restore_first`
  # answers "which folder must be restored first": nil for none, the folder's NAME, or :missing
  # when the folder's row is gone altogether.
  #
  # ONE ANSWER, READ BY THE ROW AND BY THE REFUSAL. They used to work it out separately and
  # disagreed: the refusal named the folder whose delete took the file, the row named the nearest
  # one, so two levels down in a deleted folder the row sent the maker to a folder that was
  # refused the same way. The row also said "in Trash too" of any folder it could not resolve, a
  # folder removed outside the app included, which is not in the Trash list at all.
  Origin = Data.define(:parent_node_id, :path, :restore_first)

  private

  # AT MOST FOUR QUERIES FOR THE WHOLE LIST, never a walk per row: the rows, one pluck of the live
  # folders (Maker::LibraryTree, the walk the Library's flat view uses), the parents of the rows
  # whose chain is broken, and the trash entries those rows and parents name. `current_user.nodes`
  # is what every backend's `trashed` reads, chunk_remote's mirror included.
  def origins_for(entries)
    listed = entries.to_set(&:node_id)
    rows = current_user.nodes.where(node_id: listed.to_a).pluck(:node_id, :parent_node_id, :trash_root_node_id)
    tree = Maker::LibraryTree.new(current_user)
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

  # THE FOLDER WHOSE DELETE TOOK THIS ROW, where the catalog records one: share and s3 write
  # `trash_root_node_id` (FileLayer::TrashMembership). The row's own entry first, else its
  # parent's, and only one STILL IN THE TRASH (Node.trash_entry_roots). Failing that, the parent
  # itself, and only when the parent is a row of this very list: chunk_remote's mirror writes no
  # entry and lists every tombstone, so it names the parent, which is what its server checks.
  def restore_first(id, parent, own_entry, parents, entries_in_trash, listed)
    name, parents_entry = parents[parent]
    entry = [ own_entry, parents_entry ].compact.without(id).find { |root| entries_in_trash.key?(root) }
    return entries_in_trash[entry].first if entry
    return :missing if name.nil?

    name if listed.include?(parent)
  end

  # THE ONE THING THAT MAKES restore_refusal_message HONEST RATHER THAN A GUESS: it does not
  # infer the orphan condition from e.message (see the rescue_from comment above for why that
  # would be fragile), it RE-DERIVES it from this app's own catalog, and from the SAME lookup the
  # Trash page drew the row with, so the two cannot give different advice. Root-level, an unknown
  # node, a live folder (the occupied-destination clobber lands here): `restore_first` is nil for
  # all of them, and they get the same flattened message every other UnsupportedOperation has
  # always gotten, because naming a folder would be actively wrong advice for those cases.
  def restore_refusal_message
    first = origins_for(FileLayer.current.trashed(current_user))[params[:id]]&.restore_first
    return "Couldn't restore that item." if first.nil?

    "That file's folder was deleted too. Restore #{first == :missing ? "the folder" : first.inspect} " \
      "first, and its contents come back with it."
  end
end
