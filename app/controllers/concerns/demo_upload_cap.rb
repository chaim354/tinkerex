# The shared demo's per-file cap (Tinkerex::Demo), on both upload doors (the share/s3 multipart POST
# and the presigned flow's begin), so they cannot cap differently. Each includer declares the
# before_action after its capability gate and before the door touches the port.
module DemoUploadCap
  extend ActiveSupport::Concern

  private

  # The demo library is shared by every visitor and emptied only nightly, so this cap and the reset
  # together bound it. Every other account passes through.
  #
  # The whole request, not file by file: the cap is knowable before any write, so a selection with one
  # file over it writes nothing and names that file. HTML gets a redirect with the sentence; JSON
  # callers read `error` off a 413.
  #
  # On the presigned door the size is the browser's declaration, because the bytes never reach Rails
  # (§15); it is the same value that door commits.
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
