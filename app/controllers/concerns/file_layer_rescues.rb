# THE PORT'S ANSWERS FOR THE FILE LIBRARY'S WEB DOORS, MAPPED ONCE (CLAUDE.md §14a). FilesController
# and every Files::* controller split out of it (uploads, scans, blobs, the embed, the inspector,
# history, rename and move ...) include this one concern, so each condition has exactly one answer
# however many controllers the doors are spread across. Never a copy of a handler in an includer.
module FileLayerRescues
  extend ActiveSupport::Concern

  # UNREACHABLE IS THE ONE SENTENCE FOR IT, here and on the JSON doors that hand it to the editor and
  # the history panel to print (UX audit D10, 2026-11-02) — the port's own FetchError text
  # ("…ENOENT and the library root looks unmounted") is written for an operator.
  UNREACHABLE = "Couldn't reach your library. Try again.".freeze

  included do
    # A node id that doesn't belong to current_user (or doesn't exist) -> 404, never a 500
    # and never another user's data (all lookups are scoped to current_user).
    # The port's answer for "that file is genuinely gone" (a tombstone, a storage_path that
    # escapes the library root, a version-less node). Mapped HERE rather than at the call site so
    # every action that touches the port gets one answer: the call-site rescue would have to be
    # repeated per action, and the one that gets forgotten 500s. FileLayer::NotFound is a
    # StandardError (unlike NotImplementedError, a ScriptError), so rescue_from reaches it.
    #
    # Deliberately the SAME shape as RecordNotFound above: from the browser's side "no such node"
    # and "no such bytes" are one condition, and the user cannot act on the difference.
    rescue_from ActiveRecord::RecordNotFound, FileLayer::NotFound do
      respond_to do |format|
        format.html { redirect_to files_path, alert: "File not found." }
        format.any  { head :not_found }
      end
    end

    # THE THREE PORT CONDITIONS, MAPPED IN ONE PLACE, AND THE POINT IS THAT THEY ARE DIFFERENT
    # ANSWERS. NotImplementedError is deliberately absent from all of them (see
    # LibraryCapabilities): it is a wiring bug, it should be a loud 500, and the capability gates in
    # the including controllers are what keep it unreachable.
    #
    # FetchError = we could not reach the bytes RIGHT NOW: an unmounted share, a full NAS, a creds
    # blip, a 5xx from the bucket. 503 + a retry-shaped message, and above all NOT the 404 above:
    # "your file is gone" is terminal and this condition is not. Share#download raises this and
    # nothing caught it before this task, so an unmounted library 500'd -- the fix waited for here
    # deliberately, because a lone rescue in one action would have been a second copy of a mapping
    # that belongs at the controller.
    rescue_from FileLayer::FetchError do
      respond_to do |format|
        format.html { redirect_to files_path, alert: UNREACHABLE }
        format.any  { render json: { error: "fetch_error" }, status: :service_unavailable }
      end
    end

    # UnsupportedOperation = the REQUEST is wrong for THIS node (share-mode delete on a directory).
    # A client condition, knowable only per-node at runtime, so Capabilities -- which is
    # per-deployment -- cannot gate it and 501 would be the wrong answer twice over.
    #
    # THE HTML ANSWER IS A SENTENCE FOR A MAKER, CHOSEN BY THE DOOR, NEVER THE PORT'S MESSAGE (UX audit
    # D10, 2026-11-02). That message is written for a log: chunk_remote's carries the sync server's
    # wire code ("<path>: parent_deleted"), s3's names a raw node id and its copy cap. Matching on its
    # wording would couple a flash to text another repository can reword (TrashController's rule, one
    # door over), so the ACTION the maker took picks the sentence — #unsupported_sentence. The JSON
    # answer keeps the message: its callers (lib/chunk_upload.js, the editor) read `error` and the
    # clobber wording there is pinned ("already exists", UploadBatch's own comment).
    rescue_from FileLayer::UnsupportedOperation do |e|
      respond_to do |format|
        format.html { redirect_to files_path, alert: unsupported_sentence }
        format.any  { render json: { error: e.message }, status: :unprocessable_entity }
      end
    end
  end

  private

  # THE rescue_from's SENTENCE FOR A REFUSED REQUEST (UX audit D10), picked by the door, never read
  # off the port's message. FilesController#destroy, Files::RenamesController and
  # Files::MovesController answer their own refusals where they happen, on the page they came from;
  # what reaches here on the HTML door is the single-file UPLOAD (FilesController#create — never
  # Files::UploadsController#create, the two-phase JSON door, hence the controller_path), whose
  # only refusal on both writable adapters is the clobber — "already exists" is the wording
  # share_delivery_test and s3_write_test pin, and UploadBatch's per-file sentence says it too.
  def unsupported_sentence
    if controller_path == "files" && action_name == "create"
      "A file with that name already exists in this folder. Rename one of them, then upload again."
    else
      "That can't be done to this file here."
    end
  end
end
