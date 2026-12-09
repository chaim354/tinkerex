# Writes several files through the port in one request, for both upload doors.
#
# One file's failure must not lose the others, which is why this is a shared loop rather than
# `uploads.each` at each door: a `rescue_from` that redirects would abandon every file after the
# first refusal. Each write is isolated here and its refusal reported
# (ProjectFolderIntake#refused_sentence), because a batch that silently drops a file is worse than one
# that refuses loudly. All three of the port's per-file refusals are isolated, including NotFound,
# which `write` raises for a reserved name, a non-leaf name, an oversized file and a vanished parent.
#
# Writes are sequential and in selection order on purpose: S3's clobber check is a check, not a lock
# (§14a), so two same-named files written in parallel could silently overwrite; sequentially, the
# second is refused with a message.
module UploadBatch
  extend ActiveSupport::Concern

  # Returns [written, refused, errors]:
  #   written — the FileLayer::FileInfo of every file that landed, in selection order
  #   refused — { filename => reason }, in selection order, for anything the port turned away
  #   errors  — the exceptions themselves, so a single-file caller can re-raise them and let its
  #             `rescue_from` answer. Do not swallow them: the JSON door's caller
  #             (measure_controller.js) reads `data.error` off the 422 to say "already exists", and
  #             an absorbed raise turns that into a redirect the fetch cannot read.
  #
  # Yields each FileInfo with its upload, so a caller can do more per file (attach it to a build-log
  # entry) without this concern knowing what an attachment is.
  def write_batch(uploads, parent_node_id:)
    written = []
    refused = {}
    errors  = []

    # Anything that is not an uploaded file is dropped: the param is user-controlled and a hand-made
    # POST can carry a String, a Hash or nothing, and a 500 is the wrong answer to that.
    uploads.select { |u| u.respond_to?(:original_filename) }.each do |upload|
      name = upload.original_filename
      begin
        info = FileLayer.current.write(current_user, parent_node_id:, name:, io: upload)
        # The one shared stat-then-enqueue. Best-effort: it answers nil rather than raising, because
        # a preview is not part of the write's success.
        Addons::LibraryOutput.enqueue_preview(current_user, info.node_id, name)
        yield(info, upload) if block_given?
        written << info
      rescue FileLayer::UnsupportedOperation => e
        # Tests pin "already exists" on both writable backends. Any rewording must still say the name
        # is taken, never that the file is missing (§14a).
        refused[name] = "a file of that name already exists"
        errors << e
      rescue FileLayer::FetchError => e
        refused[name] = "the library could not be reached"
        errors << e
      rescue FileLayer::NotFound => e
        # Names no cause, because it must stay true for every NotFound the write raises.
        refused[name] = "the library cannot store it"
        errors << e
      end
    end

    [ written, refused, errors ]
  end
  # Private, or Rails counts it as an action on every controller that includes this concern.
  private :write_batch
end
