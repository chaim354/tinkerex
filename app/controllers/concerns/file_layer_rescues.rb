# The port's answers for the file library's web doors, mapped once (CLAUDE.md §14a). FilesController
# and every Files::* controller include this, so each condition has exactly one answer however many
# controllers the doors are spread across. Never copy a handler into an includer.
module FileLayerRescues
  extend ActiveSupport::Concern

  # The one sentence for an unreachable library, here and on the JSON doors whose callers print it.
  # The port's own FetchError text is written for an operator.
  UNREACHABLE = "Couldn't reach your library. Try again.".freeze

  included do
    # A node that is not current_user's, does not exist, or whose bytes are genuinely gone: 404,
    # never a 500 and never another user's data. One answer, because the user cannot act on the
    # difference between "no such node" and "no such bytes".
    rescue_from ActiveRecord::RecordNotFound, FileLayer::NotFound do
      respond_to do |format|
        format.html { redirect_to files_path, alert: "File not found." }
        format.any  { head :not_found }
      end
    end

    # The three port conditions are deliberately different answers. NotImplementedError is absent
    # on purpose (LibraryCapabilities): it is a wiring bug and must stay a loud 500.
    #
    # FetchError: the bytes cannot be reached right now (unmounted share, bucket 5xx). 503 with a
    # retry message, and never the 404 above: "your file is gone" is terminal and this is not.
    rescue_from FileLayer::FetchError do
      respond_to do |format|
        format.html { redirect_to files_path, alert: UNREACHABLE }
        format.any  { render json: { error: "fetch_error" }, status: :service_unavailable }
      end
    end

    # UnsupportedOperation: the request is wrong for this node. It is knowable only per node at
    # runtime, so a per-deployment capability cannot gate it, and 501 would be wrong.
    #
    # The HTML answer is a sentence chosen by the door, never the port's message, which is written
    # for a log and on chunk_remote is the sync server's wire code; matching its wording would couple
    # a flash to another repo's text. The JSON answer keeps the message, because its callers read
    # `error` and the clobber wording "already exists" is pinned.
    rescue_from FileLayer::UnsupportedOperation do |e|
      respond_to do |format|
        format.html { redirect_to files_path, alert: unsupported_sentence }
        format.any  { render json: { error: e.message }, status: :unprocessable_entity }
      end
    end
  end

  private

  # Doors that refuse in place (delete, rename, move) answer their own refusals. On the HTML door,
  # what reaches here is the single-file upload (FilesController#create), whose only refusal on
  # both writable adapters is the clobber, so it gets the "already exists" wording. The check names
  # the controller as well as the action because other controllers that include this also have a
  # `create` (uploads, restores, scans), and theirs is not a clobber.
  def unsupported_sentence
    if controller_path == "files" && action_name == "create"
      "A file with that name already exists in this folder. Rename one of them, then upload again."
    else
      "That can't be done to this file here."
    end
  end
end
