# The onboarding wizard: Choose, Tour, Project, Files, Done, on one of two tracks, `files` or
# `models` (3D printing). The track lives in the URL, constrained by the routes, and is never
# stored. The one piece of state is `users.onboarding_pending`: the doors that make an account set
# it, Recent redirects a pending account here (the only redirect in), and Skip or a project made
# here clears it.
#
# This controller is Choose; the other steps are the Welcome:: controllers, sharing Welcome::Wizard.
class WelcomeController < ApplicationController
  STEPS = { choose: "Choose", tour: "Tour", project: "Project", files: "Files", done: "Done" }.freeze

  # Every kind but `print`, which is the 3D track's.
  FILES_KINDS = (Project::KINDS - %w[print]).freeze

  def show; end
end
