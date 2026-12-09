module Files
  # One file's git history, as JSON for the file page's history panel.
  class HistoriesController < ApplicationController
    include FileLayerRescues
    include FileHistory

    # GET /files/:id/history, fetched after the page renders so the page never waits on a git walk.
    #
    # `stopped` reaches the wire verbatim. Path filtering is sparse, so an empty `entries` usually
    # means "we stopped looking", not "nothing happened"; only "exhausted" lets the panel say a file
    # has no earlier history. Collapse it to a constant or a boolean and the UI lies quietly.
    def show
      node, root = repo_context!
      walker, code, reason = open_history(root)
      return render json: no_history(code, reason) if walker.nil?

      rel = repo_relative_path(node, root)
      return render json: no_history("no_repo", "This file's folder is no longer in the library.") if rel.nil?

      result = walker.for_path(rel, walk_limit: history_walk_limit)
      render json: {
        stopped: result.stopped.to_s,
        walked: result.walked,
        # Always true here (open_history refuses "no_worktree"), but asked of the capability rather
        # than written as a literal so it cannot become a lie if that gate is loosened.
        restorable: FileLayer.current.capabilities.local_worktree?,
        # `time` is the instant for <time datetime>; `at_label` is the app's own timestamp format,
        # which the panel prints instead of the browser's toLocaleString().
        entries: result.entries.map { |e|
          { oid: e.oid, short_oid: e.short_oid, subject: e.subject,
            author: e.author_name, time: e.time.in_time_zone.iso8601, at_label: helpers.time_label(e.time) }
        }
      }
    end

    private

    # The same keys as a successful walk, so the panel reads one shape. `stopped` is never
    # "exhausted" here: none of these conditions establishes that the file has no history.
    def no_history(code, reason)
      { stopped: code, reason:, walked: 0, restorable: false, entries: [] }
    end

    # Bounded by the service's ceiling however the parameter is spelled: the cap is a correctness
    # rule, not an optimisation. Missing, zero, negative or junk means the default, not an error.
    def history_walk_limit
      requested = params[:walk_limit].to_i
      return Git::History::DEFAULT_WALK_LIMIT if requested <= 0

      requested.clamp(1, Git::History::MAX_WALK_LIMIT)
    end
  end
end
