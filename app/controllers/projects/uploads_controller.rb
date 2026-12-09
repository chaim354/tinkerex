module Projects
  # A build-log entry's inline photo upload, for the writable backends (share/s3). The bytes come up
  # in one multipart POST and go straight to the port, and each file that lands is attached to the
  # entry as an image. chunk_remote never posts here: its inline upload is the browser's two-phase
  # flow, which then posts the node_id to entry_photos_path.
  class UploadsController < ApplicationController
    before_action :require_port_writable!
    # The shared demo's per-file cap (Tinkerex::Demo). The whole selection is refused if one file is
    # over, so nothing is written (DemoUploadCap#refuse_oversized_demo_upload! has the argument).
    before_action :refuse_oversized_demo_upload!, only: :create

    # For the batch sentences only. Not the eager nudge: this door writes at the library root, which
    # no project owns.
    include ProjectFolderIntake
    include UploadBatch

    # The port's three per-file refusals, for a single file (UploadBatch reports them for a batch and
    # re-raises only when one file was sent). Each redirects back to the upload button with an alert.
    #
    # UnsupportedOperation: the name is taken at the library root.
    rescue_from FileLayer::UnsupportedOperation do
      redirect_back_or_to projects_path,
                          alert: "Couldn't upload that file — a file with the same name may already exist."
    end
    # FetchError: the library is unreachable right now. Retryable.
    rescue_from FileLayer::FetchError do
      redirect_back_or_to projects_path, alert: "Couldn't reach your library. Try again."
    end
    # NotFound: the port will not store this file (a reserved or non-leaf name, or more than
    # FileLayer::MAX_BYTES). Without this arm those are 500s. A vanished parent cannot happen here,
    # because the destination is the root.
    rescue_from FileLayer::NotFound do
      redirect_back_or_to projects_path,
                          alert: "Couldn't upload that file — the library cannot store a file " \
                                 "with that name or size."
    end

    # Photos go to the library root. The attach runs inside the per-file block, so a refused photo
    # attaches nothing.
    def create
      entry = current_user.build_log_entries.find(params[:build_log_entry_id])
      files = Array(params.require(:file))

      written, refused, errors = write_batch(files, parent_node_id: nil) do |info|
        entry.file_attachments.create!(user: current_user, node_id: info.node_id, role: "image")
      end

      if written.empty?
        # A single refused file re-raises so the `rescue_from` above answers it.
        raise errors.first if files.size == 1 && errors.any?

        return redirect_to(after_upload_url(entry), alert: refused_sentence(refused))
      end

      redirect_to after_upload_url(entry), notice: batch_upload_notice(written.map(&:name), nil, refused:)
    end

    private

    def refuse_oversized_demo_upload!
      return unless Tinkerex::Demo.demo?(current_user)

      refusal = Array(params[:file]).select { |u| u.respond_to?(:original_filename) }.lazy.filter_map { |u|
        Tinkerex::Demo.upload_refusal(current_user, name: u.original_filename, size: u.size)
      }.first
      redirect_back_or_to(projects_path, alert: refusal) if refusal
    end

    # The entry's project page, unless the caller passes `redirect_url`. `url_from` is Rails' own
    # open-redirect guard: it answers only a same-host or relative path and nil otherwise, so a
    # tampered value falls back to the project page instead of leaving the app or raising.
    def after_upload_url(entry)
      url_from(params[:redirect_url]) || project_path(entry.project)
    end

    # The web refusal (a redirect), not the JSON 501: this is a browser action, and the control is
    # only rendered on writable backends.
    def require_port_writable!
      return if FileLayer.current.capabilities.port_writable?
      redirect_to root_path, alert: "This deployment uploads through the two-phase flow."
    end
  end
end
