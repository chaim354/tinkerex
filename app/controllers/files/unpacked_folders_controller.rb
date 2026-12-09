module Files
  # THE CATALOG NUDGE AFTER A MODEL ZIP IS UNPACKED (2026-10-21), split out of
  # Files::UnpacksController (its `finish` action until the REST refactor, 2026-12-09). The route
  # (POST /files/unpacked) and its helper are unchanged; Files::UnpacksController makes the folders.
  class UnpackedFoldersController < ApplicationController
    # POST /files/unpacked (JSON) { folder_node_id } -> 202
    #
    # ENQUEUES, NEVER SWEEPS: nothing sweeps inside a web request (Maker::ModelIntake::MAX_MODELS
    # says why there is no in-request cap), and the job's own limits_concurrency discards a second
    # nudge while one is queued. Without it the model card waits for the next 15-minute sweep.
    def create
      folder = current_user.nodes.present.find_by(node_id: params.require(:folder_node_id).to_s, kind: "dir")
      return render(json: { error: "not_found" }, status: :not_found) unless folder

      Maker::ModelIntakeJob.perform_later(user_id: current_user.id)
      head :accepted
    end
  end
end
