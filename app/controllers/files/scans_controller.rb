module Files
  # A LIBRARY SCAN, AS A RESOURCE: `show` says when this user's last scan finished (the poll), and
  # `create` asks for one now (the Rescan button). Split out of FilesController's `scan_status` and
  # `rescan` actions (2026-12-09); the routes, helpers and answers are unchanged.
  class ScansController < ApplicationController
    include FileLayerRescues
    include FileTypeFilter

    # THE RESCAN GATE, AND WHY IT IS NOT require_capability!. That concern renders a JSON 501 --
    # the v1 API's shape, right for a machine client. #create is a browser action reached from a
    # button, so its refusal is the SAME idiom every rescue_from in FileLayerRescues uses: redirect to files_path
    # with a flash alert. A human who somehow POSTs here (the button is hidden in chunk mode) gets a
    # page, not raw JSON. It still reads capabilities through the ONE named mechanism the concern
    # exposes (`capabilities`), so there is no second way to reach them (§9a-3). Defense in depth:
    # the hidden button is UX, this gate is the guarantee -- an ungated POST would enqueue a job
    # whose #perform then raises ArgumentError, since a chunk backend has no observer.
    before_action :require_scannable!, only: :create

    # GET /files/scan_status (JSON) — when this user's last library scan FINISHED, or null.
    #
    # ONE KEY, AND THE CLIENT OWNS THE COMPARISON. The page renders the stamp it was built with into
    # `data-scanreload-since-value`; the poller reloads when this answer is present and different.
    # That is the whole mechanism, and it needs nothing else to be correct: a scan that finished and
    # changed nothing still advances the stamp, and reloading to see "nothing new" is the honest
    # outcome of pressing Rescan.
    #
    # `running:` IS DELIBERATELY ABSENT, AND BOTH SOURCES FOR IT WERE REJECTED RATHER THAN OVERLOOKED.
    # (1) Solid Queue's semaphore: Library::ScanJob's `limits_concurrency` duration is ONE HOUR, a
    # safety valve for a dead worker rather than a runtime, so after a crash it would answer "running"
    # for an hour — and those tables do not exist under the test adapter, so no assertion here could
    # ever catch that. (2) A cache flag set at the top of #perform: §14e's rate-limit lesson exactly —
    # the test env's store would make the flag unfalsifiable, so its guard would pass for the wrong
    # reason. A key that can lie is worse than a key that is missing; the client bounds its own wait
    # instead and says something true when it gives up.
    #
    # NOT GATED ON `scannable`. require_scannable! answers a browser button with a redirect and a
    # flash, which is right for #create and nonsense for a poller. chunk_remote renders no element
    # that polls this, and null is its true answer forever.
    def show
      render json: { scanned_at: current_user.library_scanned_stamp }
    end

    # POST /files/rescan — trigger an immediate reconcile of a share/s3 library instead of waiting
    # for the 15-minute recurring Library::ScanJob.
    #
    # ENQUEUE, NOT INLINE. A scan walks the whole NAS or lists the whole bucket; running it in the
    # request would block Puma and could time out on a large library. The enqueue hands it to Solid
    # Queue (which runs in Puma via SOLID_QUEUE_IN_PUMA -- the same worker the recurring sweep
    # already relies on), and the user refreshes in a moment. The gate above (require_scannable!) is
    # what keeps this off chunk mode, where #perform would raise ArgumentError for want of an
    # observer.
    #
    # THROUGH .enqueue_for, WHICH IS THE PER-USER DOOR -- ScanJob.scan_all! is the all-users SCHEDULE
    # gate, and a bare perform_later here is not a shortcut past either one, it is a DIFFERENT
    # ENQUEUE. `.enqueue_for` is the one place that decides what may be serialized into the queue's
    # database, and it decides two things this action would otherwise get wrong in opposite
    # directions: a share scan must carry its `root:`, because that is the only thing telling an
    # operator reading the failed-jobs table WHICH root refused; an s3 scan must carry none, because
    # an s3 library's target is a bucket plus the credentials to reach it and those must never be
    # written there. This button was a third enqueuer naming neither, so a failed rescan from the
    # Files page was anonymous on exactly the deployment where the root is the useful half.
    #
    # The redirect returns the user to WHAT THEY WERE LOOKING AT, folder or type filter, because the
    # button carries files_query_base and landing at the unfiltered root after a rescan is a lost
    # place. `ext` goes back through resolve_exts rather than being echoed from params: the same
    # whitelist that guards FilesController#index guards this, so a hand-edited value cannot ride a redirect.
    def create
      Library::ScanJob.enqueue_for(current_user)
      where = { folder: params[:folder].presence, ext: resolve_exts.presence&.join(",") }.compact
      # `scanning: 1` IS WHAT THE PAGE READS to render the poll element, exactly as the project page's
      # own scan door does (Projects::ScansController#enqueue_scan) — one marker, one meaning, two
      # doors. The element's own url is this same path WITHOUT the marker, which is what stops the
      # reloaded page polling again.
      #
      # THE FLASH NO LONGER SAYS "refresh in a moment" (stage 4, S4-3): it said that because nothing
      # here knew when a scan ended. Now something does, and promising a refresh the page will
      # actually perform is the difference story 2.11 named.
      redirect_to files_path(where.merge(scanning: 1)),
                  notice: "Scanning your library. This page refreshes when the scan finishes."
    end

    private

    # Chunk mode's catalog is the sync engine's changelog; a manual scan is meaningless there. Reads
    # the SAME `capabilities` the views and the v1 gate read (no second path to the answer), but
    # answers the WEB way -- a redirect with an alert, not the concern's JSON 501.
    def require_scannable!
      return if capabilities.scannable?

      redirect_to files_path,
                  alert: "This library doesn't support manual rescans."
    end
  end
end
