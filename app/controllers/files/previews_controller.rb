module Files
  # "Use this view as preview": the 3D viewer posts the angle the maker chose as a PNG, and it is the
  # file's thumbnail until the content changes (Previews::Enqueue treats a viewer row at the current
  # content token as current).
  #
  # The PNG passes through Rails, and §15 permits it: §15 keeps library bytes out of Rails, and a
  # preview is app-owned derived data, as POST /v1/previews already accepts from a device.
  #
  # The row is written `ready`, never in flight: `Enqueue.needs_job?` trusts a viewer row at current
  # content before its stall check, so a `pending` one would wait forever for a job that never comes.
  class PreviewsController < ApplicationController
    MAX_BYTES = 2.megabytes
    MAX_SIDE = 1024
    PNG_MAGIC = "\x89PNG\r\n\x1A\n".b.freeze

    # A node that is not this user's live file and one whose bytes vanished before the stat are one
    # answer to a browser.
    rescue_from ActiveRecord::RecordNotFound, FileLayer::NotFound do
      respond_to do |format|
        format.html { redirect_to files_path, alert: "File not found." }
        format.any  { head :not_found }
      end
    end

    # POST /files/:node_id/preview { image }
    def create
      node = live_file!
      upload = params[:image]
      return refuse("Choose an image to use as the preview.") unless upload.respond_to?(:read)
      return refuse("The preview image is too large.") if upload.size > MAX_BYTES

      bytes = upload.read.b
      width, height = png_size(bytes)
      return refuse("The preview must be a PNG image.") if width.nil?
      return refuse("The preview image is too large.") if width > MAX_SIDE || height > MAX_SIDE

      token = FileLayer.current.stat(current_user, node_id: node.node_id).content_token
      preview = current_user.previews.find_or_initialize_by(node_id: node.node_id, kind: "thumbnail")
      preview.assign_attributes(
        source: "viewer", status: "ready", version_id: token, width:, height:, error: nil,
        renderer_revision: Previews::Enqueue.revision_for_name(node.name, "thumbnail")
      )
      preview.asset.attach(io: StringIO.new(bytes), filename: "thumbnail-viewer-#{preview.node_id}.png",
                           content_type: "image/png")
      preview.save!

      respond_to do |f|
        f.json { render json: { url: url_for(preview.asset) }, status: :created }
        f.html { redirect_to file_path(node.node_id), notice: "Saved this view as the preview of #{node.name}." }
      end
    rescue FileLayer::FetchError
      refuse("The library isn't reachable right now. Try again in a moment.", status: :service_unavailable)
    end

    # DELETE /files/:node_id/preview: back to the renderer. `rebuilding`, not `pending`, so the
    # maker's picture stays up until the render lands. The revision is restamped so the landing
    # render is current at once, not one renderer bump behind.
    def destroy
      node = live_file!
      preview = current_user.previews.find_by(node_id: node.node_id, kind: "thumbnail")
      if preview&.viewer?
        preview.update!(source: "renderer", status: "rebuilding",
                        renderer_revision: Previews::Enqueue.revision_for_name(node.name, "thumbnail"))
        GeneratePreviewJob.perform_later(preview.id, filename: node.name)
      end
      redirect_to file_path(node.node_id), notice: "Switched #{node.name} back to the automatic preview."
    end

    private

    # Scoped through current_user: a foreign or tombstoned node_id is a 404.
    def live_file! = current_user.nodes.present.find_by!(node_id: params.require(:node_id), kind: "file")

    # [width, height] from the IHDR chunk, or nil when this is not a PNG. The length check comes
    # first, or a bare signature unpacks nils and answers 500 instead of 422.
    def png_size(bytes)
      return nil unless bytes.bytesize >= 24
      return nil unless bytes.byteslice(0, 8) == PNG_MAGIC && bytes.byteslice(12, 4) == "IHDR"

      bytes.byteslice(16, 8).unpack("NN")
    end

    def refuse(message, status: :unprocessable_entity)
      respond_to do |f|
        f.json { render json: { error: message }, status: }
        f.html { redirect_to file_path(params[:node_id]), alert: message }
      end
    end
  end
end
