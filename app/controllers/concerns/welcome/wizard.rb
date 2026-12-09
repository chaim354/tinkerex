module Welcome
  # WHAT THE WIZARD'S STEPS SHARE (the onboarding wizard; WelcomeController's header describes it):
  # the track, read off the URL where config/routes.rb constrains it and never stored; the project a
  # later step is about; and the one write that ends the pending state.
  module Wizard
    extend ActiveSupport::Concern

    included do
      helper_method :track
    end

    private

    def track = params[:track]

    def set_project
      @project = current_user.maker_projects.find_by!(slug: params[:project].to_s)
    end

    def finish_onboarding!
      current_user.update_column(:onboarding_pending, false) if current_user.onboarding_pending?
    end
  end
end
