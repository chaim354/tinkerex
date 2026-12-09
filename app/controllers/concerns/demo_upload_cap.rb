# THE SHARED DEMO'S PER-FILE CAP (Tinkerex::Demo), on BOTH upload doors: FilesController#create (the
# share/s3 multipart POST) and Files::UploadsController#create (the two-phase presigned flow's begin).
# Each includer declares the before_action after its capability gate and before the door touches the
# port. One concern, so the two doors cannot cap differently.
module DemoUploadCap
  extend ActiveSupport::Concern

  private

  # THE SHARED DEMO'S PER-FILE CAP. The demo library is every visitor's and is emptied only by the
  # nightly reset, so the reset and this cap together are what bound it. Every other account passes
  # straight through, whatever the size.
  #
  # THE WHOLE REQUEST, NOT FILE BY FILE. The cap is knowable before any write, so a selection holding
  # one file over it writes nothing and names that file; UploadBatch isolates per file only what the
  # port can discover mid-batch. The HTML door answers as a refused batch does, a redirect with the
  # sentence; the JSON callers (lib/chunk_upload.js, both doors) read `error` off a 413.
  #
  # ON THE PRESIGNED DOOR THE SIZE IS THE BROWSER'S DECLARATION, because the bytes never reach Rails
  # there (§15): `size` is what this door has, and it is the same value Files::UploadsController#create
  # commits.
  def refuse_oversized_demo_upload!
    return unless Tinkerex::Demo.demo?(current_user)

    refusal =
      if controller_path == "files/uploads"
        Tinkerex::Demo.upload_refusal(current_user, name: params[:name].to_s, size: params[:size].to_s.to_i)
      else
        Array(params[:file]).select { |upload| upload.respond_to?(:original_filename) }.lazy.filter_map { |upload|
          Tinkerex::Demo.upload_refusal(current_user, name: upload.original_filename, size: upload.size)
        }.first
      end
    return unless refusal

    respond_to do |format|
      format.html { redirect_back_or_to files_path, alert: refusal }
      format.any  { render json: { error: refusal }, status: :content_too_large }
    end
  end
end
