module Welcome
  # GET /welcome/:track/tour — the wizard's Tour step (WelcomeController's header).
  class ToursController < ApplicationController
    include Wizard

    def show; end
  end
end
