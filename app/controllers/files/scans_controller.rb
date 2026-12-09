module Files
  # A library scan as a resource: `show` says when this user's last scan finished (the poll),
  # `create` asks for one now (the Rescan button).
  class ScansController < ApplicationController
    include FileLayerRescues
    include FileTypeFilter

    # Not require_capability!, which renders the v1 API's JSON 501; a browser button gets a redirect
    # with an alert. The hidden button is UX and this gate is the guarantee: an ungated POST on
    # chunk_remote would enqueue a job that raises for want of an observer.
    before_action :require_scannable!, only: :create

    # GET /files/scan_status (JSON): when this user's last scan finished, or null.
    #
    # One key, and the client owns the comparison: it reloads when the answer differs from the stamp
    # the page was rendered with. A scan that changed nothing still advances the stamp.
    #
    # `running:` is deliberately absent. Solid Queue's concurrency semaphore lasts an hour after a
    # crashed worker, and a cache flag is unfalsifiable under the test store; a key that can lie is
    # worse than a missing one, so the client bounds its own wait.
    #
    # Not gated on `scannable`: a redirect is nonsense to a poller, and on chunk_remote null is the
    # true answer forever.
    def show
      render json: { scanned_at: current_user.library_scanned_stamp }
    end

    # POST /files/rescan: reconcile a share/s3 library now instead of waiting for the recurring scan.
    # Enqueued, never inline: a scan walks the whole NAS or bucket and would block Puma.
    #
    # Through `.enqueue_for`, the per-user door, never a bare perform_later: it decides what may be
    # serialized into the queue's database. A share scan must carry its `root:`, so a failed job
    # names the root that refused; an s3 scan must carry none, because its target includes
    # credentials that must never be written there.
    #
    # The redirect returns to the folder or type filter the user was on. `ext` goes back through
    # resolve_exts, the same whitelist FilesController#index uses, so a hand-edited value cannot ride
    # the redirect.
    def create
      Library::ScanJob.enqueue_for(current_user)
      where = { folder: params[:folder].presence, ext: resolve_exts.presence&.join(",") }.compact
      # `scanning: 1` is what makes the page render its poll element, the same marker the project
      # page's scan door uses. The element polls this path without the marker, so the reloaded page
      # does not poll again.
      redirect_to files_path(where.merge(scanning: 1)),
                  notice: "Scanning your library. This page refreshes when the scan finishes."
    end

    private

    # Chunk mode's catalog is the sync server's changelog, so a manual scan is meaningless there.
    def require_scannable!
      return if capabilities.scannable?

      redirect_to files_path,
                  alert: "This library doesn't support manual rescans."
    end
  end
end
