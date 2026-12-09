module Files
  # The catalog nudge after a model zip is unpacked; Files::UnpacksController makes the folders.
  class UnpackedFoldersController < ApplicationController
    # POST /files/unpacked (JSON) { folder_node_id } -> 202
    #
    # Enqueues, never sweeps: nothing sweeps inside a web request (Model::Intake::MAX_MODELS), and
    # the job's limits_concurrency discards a second nudge while one is queued.
    def create
      folder = current_user.nodes.present.find_by(node_id: params.require(:folder_node_id).to_s, kind: "dir")
      return render(json: { error: "not_found" }, status: :not_found) unless folder

      ModelIntakeJob.perform_later(user_id: current_user.id)
      head :accepted
    end
  end
end
