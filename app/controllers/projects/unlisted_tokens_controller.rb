module Projects
  # POST /projects/:project_id/unlisted_token: mint a new unlisted link and break the old one.
  #
  # The model's `mint_unlisted_token` only fills a nil column, so a link survives unlisted -> public
  # -> unlisted; this is the only way to withdraw one. Its only surface is the Publishing tab, so both
  # answers go back there.
  class UnlistedTokensController < ApplicationController
    def create
      project = current_user.projects.find_by!(slug: params[:project_id])
      unless project.unlisted?
        return redirect_to publishing_project_path(project),
                           alert: "Only an unlisted project has a link to replace."
      end

      # `update!`, not `update_column`: the validations must run, so a row that has drifted into an
      # unpublishable state is not quietly written past on its way to a new credential.
      project.update!(unlisted_token: SecureRandom.hex(16))
      # It is the link that stops working, not "anyone holding" it.
      redirect_to publishing_project_path(project),
                  notice: "Made a new unlisted link. The old one no longer works."
    end
  end
end
