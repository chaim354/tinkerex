module Tools
  # POST /tools/material/measure — files uploaded to the Material estimate, measured and added.
  # UPLOADS HAVE THEIR OWN CONTROLLER so they carry their own rate limit; re-figuring is arithmetic
  # under Estimate's caps and needs none (Tools::MaterialsController).
  class MaterialMeasurementsController < BaseController
    include MaterialEstimateForm

    UPLOADS_PER_MINUTE = 20

    rate_limit to: UPLOADS_PER_MINUTE, within: 1.minute, by: -> { current_user.id }, only: :create,
               name: "material-uploads", with: -> { too_many_uploads }

    def create
      added = Maker::Material::Sources.uploads(params[:uploads])
      render_estimate(submitted_estimate.adding(added.parts, notes: added.notes), parts_changed: true)
    end

    private

    def too_many_uploads
      note = "Paused uploads: more than #{UPLOADS_PER_MINUTE} batches in a minute. Wait a minute, then add them again."
      render_estimate(submitted_estimate.with_note(note), parts_changed: false, status: :too_many_requests)
    end
  end
end
