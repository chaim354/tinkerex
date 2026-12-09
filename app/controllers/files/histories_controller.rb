module Files
  # ONE FILE'S GIT HISTORY, AS JSON FOR THE FILE PAGE'S HISTORY PANEL, split out of FilesController's
  # `history` action (2026-12-09); the route, helper and wire are unchanged.
  class HistoriesController < ApplicationController
    include FileLayerRescues
    include FileHistory

    # GET /files/:id/history — JSON, fetched by history_controller.js AFTER the page renders. The
    # file page must not wait on a git walk: measured on the live share deployment against a
    # 333-commit repository over its real CIFS mount, a capped walk is ~104 ms cold and a full one is
    # 4,917 ms (tinkerex#178, spec part 3 rule 2).
    #
    # `stopped` REACHES THE WIRE VERBATIM, AND THAT IS THIS ENDPOINT'S WHOLE HONESTY. Path filtering
    # is sparse -- 1 of the last 50 commits touched README.md in the measured repository, against 28
    # of all 333 -- so an empty `entries` usually means "we stopped looking", not "nothing happened".
    # Only "exhausted" licenses the panel to say a file has no earlier history. Report a constant
    # here, or collapse this to a boolean, and the UI starts lying quietly with nothing going red.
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
        # STRUCTURALLY TRUE HERE -- open_history refuses "no_worktree" above -- and asked of the
        # capability anyway rather than written as a literal, so it cannot become a lie if that gate
        # is ever loosened. The panel reads this one key in every response shape.
        restorable: FileLayer.current.capabilities.local_worktree?,
        # `time` is the instant, for the row's <time datetime>; `at_label` is how every other timestamp
        # in the app reads (ApplicationHelper#time_label, in the app's zone), which the panel prints
        # rather than the browser's own toLocaleString() -- that was a fourth clock (UX audit D1).
        entries: result.entries.map { |e|
          { oid: e.oid, short_oid: e.short_oid, subject: e.subject,
            author: e.author_name, time: e.time.in_time_zone.iso8601, at_label: helpers.time_label(e.time) }
        }
      }
    end

    private

    # The SAME KEYS as a successful walk, so the panel reads one shape whatever happened. `stopped`
    # is never "exhausted" here: that value alone licenses "this file has no earlier history", and
    # none of these conditions has established anything of the kind.
    def no_history(code, reason)
      { stopped: code, reason:, walked: 0, restorable: false, entries: [] }
    end

    # Bounded by the service's own ceiling, so a caller cannot ask for an unbounded walk however they
    # spell the parameter -- the cap is a correctness rule, not an optimisation (spec part 3). A
    # missing, zero, negative or junk value is the DEFAULT rather than an error: this is a query
    # string, and the honest response to junk is the ordinary page.
    def history_walk_limit
      requested = params[:walk_limit].to_i
      return Maker::Git::History::DEFAULT_WALK_LIMIT if requested <= 0

      requested.clamp(1, Maker::Git::History::MAX_WALK_LIMIT)
    end
  end
end
