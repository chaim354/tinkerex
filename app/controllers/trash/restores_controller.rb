module Trash
  class RestoresController < ApplicationController
    include TrashOrigins

    # POST /trash/:id/restore — bring it back to the normal listing.
    #
    # ONE DOOR since Stage 2 -- the fourth of CLAUDE.md 14d's five port_writable? copies to go. This
    # branched on port_writable? because the port refused undelete in chunk mode; Chunk#undelete now
    # goes through the sync engine itself (Sync::Trash.restore, under Chunk#undelete), so every
    # backend answers this ONE call to FileLayer.current.undelete, the same as mkdir/move/delete
    # before it.
    #
    # RUNNING Sync::Trash.restore DIRECTLY AGAINST A SHARE LIBRARY IS NOT A RECOVERY -- IT IS WORSE
    # THAN DOING NOTHING, which is exactly why this action never called it on that leg and must not
    # start now: it would clear the tombstone while the bytes stay in `.trash`, leaving a live node
    # with a NULL storage_path — invisible to the scan (which only reads nodes that have one),
    # unreadable through the port, and its bytes purged after LIBRARY_TRASH_DAYS. Share/S3#undelete
    # are the real inverse — bytes back to an observable path FIRST, then revive — which only the
    # port can drive.
    #
    # THE PORT ANSWERS A FileInfo ON EVERY BACKEND, so the flash reads one field regardless of which
    # adapter served it. An orphaned restore — its own folder tombstoned by the same cascading
    # delete — no longer reaches this line at all: it raises UnsupportedOperation instead, rescued
    # in TrashOrigins. That reversal, and why, live in Chunk#undelete's own comment (the sync-engine gem) and
    # CLAUDE.md 14a, not here.
    #
    # IT LANDS BACK ON TRASH AND SAYS WHERE THE FILE WENT (UX audit B6, 2026-11-02). It landed on the
    # library root, which is neither the page the maker was on nor, usually, where the file is; Trash
    # is where the next restore is, and the notice names the folder so the file can be found there.
    def create
      info = FileLayer.current.undelete(current_user, node_id: params[:id])
      redirect_to trash_index_path, notice: restored_sentence(info)
    end

    private

    # "Restored NAME to FOLDER." — the folder it is in NOW, read from the catalog the undelete just
    # revived, because that is where the maker will go looking. A broken ancestor chain names nothing
    # rather than claim the root.
    def restored_sentence(info)
      parent = current_user.nodes.where(node_id: info.node_id).pick(:parent_node_id)
      path = Maker::LibraryTree.new(current_user).path_for(parent)
      return "Restored #{info.name}." if path.nil?

      "Restored #{info.name} to #{path.presence || "the top of the Library"}."
    end
  end
end
