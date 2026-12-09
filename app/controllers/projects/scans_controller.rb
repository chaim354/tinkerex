module Projects
  # "Refresh my library from storage now", from a project page.
  #
  # It does not scan one folder: Library::Reconciler compares observations against the whole
  # catalog, so a scan rooted at a project subfolder would see every other file as vanished and trip
  # the mass-deletion guard. It refreshes the library and lets the existing chains file per project;
  # it adds no filing logic of its own.
  class ScansController < ApplicationController
    # For the conflict clause of the flash, which has one home (docs/invariants/project-intake.md).
    include ProjectFolderIntake

    # Declared before the project lookup so throttling costs no database round-trip, which is why
    # `with:` uses the slug param. Keyed by user, because what it protects is one user's library walk.
    # It is also the answer to a double click: Library::ScanJob discards a second enqueue during a
    # running scan, so without this the user would see "Scanning…" and nothing would happen.
    # Counts in config.action_controller.cache_store, which must be a real store (§14e).
    rate_limit to: 3, within: 1.minute, by: -> { current_user.id },
               with: -> {
                 redirect_to project_path(params[:project_id]),
                             alert: "A scan just started for this library — give it a moment."
               }

    before_action :set_project

    def create
      if FileLayer.current.capabilities.scannable?
        enqueue_scan
      else
        pull_and_file
      end
    end

    private

    def set_project
      @project = current_user.projects.find_by!(slug: params[:project_id])
    end

    # share/s3: async, and it must not file anything here. A NAS walk cannot run in a request, and a
    # move made from here would race the Scanner's observations, repointing the node at its old path
    # while the bytes sit at the new one (a terminal 404 for a file that exists). Library::ScanJob
    # runs the intake inline after observing, which is what prevents that.
    #
    # `scanning: 1` makes the page poll for the scan to finish; scanreload_controller.js then
    # navigates to the param-free URL, which stops it looping.
    def enqueue_scan
      Library::ScanJob.enqueue_for(current_user)
      redirect_to project_path(@project, scanning: 1),
                  notice: "Scanning your library for new files. This page refreshes when the " \
                          "scan finishes."
    end

    # chunk_remote: synchronous, because there is no scan to race, a no-op pull is one GET and the
    # intake is capped, so the request can report real counts. The intake is not redundant with the
    # pull's own nudge, which fires only for new arrivals; files already mirrored but unfiled would
    # otherwise never move.
    #
    # Not the synchronous pull §14a forbids: that rule is about read paths, and this is an explicit
    # POST.
    def pull_and_file
      FileLayer::RemoteChangelogPullJob.perform_now(user_id: current_user.id)
      # Discovery after the pull (which is what makes another device's folder visible) and before the
      # intake, the same order Library::ScanJob uses. Through the job, not Project::Discovery, because
      # the job logs the run and chains the intake for projects it creates. `perform_now` skips the
      # job's `limits_concurrency`; this controller's rate_limit bounds it instead. EAGER_MAX_PROJECTS,
      # not the sweep's cap, because this sweep runs inside a request.
      run = ProjectDiscoveryJob.perform_now(user_id: current_user.id,
                                                   cap: Project::Discovery::EAGER_MAX_PROJECTS)
      result = @project.intake
      redirect_to project_path(@project), notice: scan_notice(result, run)
    end

    # How many created folders the flash names before it starts counting.
    SCAN_NAMES_SHOWN = 3

    # The lead-in is this door's own; what follows belongs to ProjectFolderIntake. No trailing
    # punctuation on the lead, because the conflict form turns the period into a comma. The discovery
    # sentence is appended rather than woven in: it is a separate fact about the library.
    def scan_notice(result, run)
      # Reported on every branch, the no-folder one included: discovery ran over the whole library
      # regardless of this project's folder.
      discovery = discovery_sentence(run)
      if result.status == :no_folder
        return [ "Scanned your library. #{@project.name} has no folder yet, so nothing was filed.",
                 discovery ].compact.join(" ")
      end

      # The lead does not count filed files; project_intake_sentence names them with their folders.
      lead = if result.attached.zero? && result.moved.zero?
        "Scanned your library — nothing new for #{@project.name}"
      else
        "Scanned your library — attached #{result.attached}"
      end
      [ project_intake_sentence(lead, result, unfiled_by_conflict(result, result.skips.map(&:first))),
        discovery_sentence(run) ].compact.join(" ")
    end

    # What discovery created, by name. nil when it created nothing, which is the steady state and not
    # worth a sentence. `respond_to?` rather than a nil check, because `perform_now` returns whatever
    # #perform did (nil if a callback halts). A capped run says so, or the maker would think the
    # deferred folders were refused.
    def discovery_sentence(run)
      return nil unless run.respond_to?(:created) && run.created.positive?

      shown = run.names.first(SCAN_NAMES_SHOWN)
      rest  = run.names.size - shown.size
      tail  = rest.positive? ? "#{shown.join(", ")} and #{rest} more" : shown.to_sentence
      found = "Found #{run.created} new #{"project".pluralize(run.created)}: #{tail}."
      return found unless run.status == :capped

      "#{found} That is #{run.created} of #{run.candidates} folders under " \
      "#{Project::Folders::ROOT}/; the rest on the next scan."
    end
  end
end
