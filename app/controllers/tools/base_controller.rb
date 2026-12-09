module Tools
  # Shared base for every addon's web UI. Session-authed like the rest of the web app.
  class BaseController < ApplicationController
    # Here rather than in the save doors, because any addon door may write into a project's folder
    # and so owe the eager intake nudge. Including it does not call it: a door that writes must still
    # call #intake_project_folder after the write, or it silently skips the rule (§14f).
    include ProjectFolderIntake
  end
end
