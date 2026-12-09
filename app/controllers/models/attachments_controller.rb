module Models
  # Attach an already-uploaded library node to a model (the import's final step, JSON) or detach it
  # (HTML). An attachment is a reference; it never moves bytes, so no capability gate. The role is
  # derived on the server from the node's name, never taken from the client.
  class AttachmentsController < ApplicationController
    before_action :set_model, only: %i[create destroy]

    # POST /models/:model_id/attachments (JSON) { node_id, cover? }
    def create
      node = current_user.nodes.present.find_by(node_id: params.require(:node_id))
      return render(json: { error: "not_found" }, status: :not_found) unless node

      # create_or_find_by!, not create!: file_attachments has a unique index, so a double-click or a
      # retry would 500 on RecordNotUnique. "Already attached" is the request's intent satisfied, so
      # it reads back the row that won (see Project::Attacher#call).
      att = @model.file_attachments.create_or_find_by!(user: current_user, node_id: node.node_id) do |a|
        a.role = FileAttachment.role_for(node.name)
      end
      @model.update!(cover_node_id: node.node_id) if ActiveModel::Type::Boolean.new.cast(params[:cover])
      # Only for a new row: an existing attachment's extraction already ran when it was created.
      if att.previously_new_record? && att.role == "instructions"
        ExtractPdfMetadataJob.perform_later(model_id: @model.id, node_id: node.node_id)
      end
      # 200, not 201, when the row already existed, as Projects::AttachmentsController answers.
      render json: { id: att.id, node_id: att.node_id, role: att.role },
             status: att.previously_new_record? ? :created : :ok
    end

    # DELETE /models/:model_id/attachments/:id: removes the reference only; the file is untouched.
    # Scoped through the model, so one model's URL cannot detach another's attachment.
    def destroy
      att = @model.file_attachments.find(params[:id])
      att.destroy!
      redirect_back_or_to model_path(@model), notice: "Removed the file from #{@model.title}."
    end

    private

    def set_model
      @model = current_user.models.find_by!(slug: params[:model_id])
    end
  end
end
