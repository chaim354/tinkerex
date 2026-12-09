module Projects
  # Inline photos on a build-log entry: attach an existing image node to the entry, or remove the
  # reference. A reference only, with database-scoped ownership and no byte writes. #create answers
  # JSON too, for the chunk_remote inline upload (uploader_controller.js).
  class EntryPhotosController < ApplicationController
    def create
      entry = current_user.build_log_entries.find(params[:build_log_entry_id])
      node = current_user.nodes.present.find_by(node_id: params.require(:node_id))
      if node
        # create_or_find_by!, not create!: a double-click or an uploader retry races the unique index,
        # and "already attached" is the request's intent satisfied, not an error.
        att = entry.file_attachments.create_or_find_by!(user: current_user, node_id: node.node_id) do |a|
          a.role = "image"
        end
        respond_to do |format|
          format.html { redirect_to project_path(entry.project), notice: "Added the photo #{node.name}." }
          # 200, not 201, when the photo was already attached, as in the other attach doors.
          format.json { render json: { node_id: att.node_id, role: att.role },
                              status: att.previously_new_record? ? :created : :ok }
        end
      else
        respond_to do |format|
          format.html { redirect_to project_path(entry.project), alert: "That image isn't in your library." }
          format.json { render json: { error: "not_found" }, status: :not_found }
        end
      end
    end

    def destroy
      att = current_user.file_attachments.find(params[:id])
      entry = att.attachable
      att.destroy!
      redirect_to project_path(entry.project), notice: "Removed the photo."
    end
  end
end
