module Welcome
  # POST /welcome/skip — leave the onboarding wizard (WelcomeController's header) from any step.
  class SkipsController < ApplicationController
    include Wizard

    def create
      finish_onboarding!
      redirect_to root_path, status: :see_other
    end
  end
end
