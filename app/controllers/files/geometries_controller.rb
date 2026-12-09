module Files
  # THE MEASURE VIEW'S COORDINATE PAYLOAD FOR ONE FILE, split out of FilesController's `geometry`
  # action (2026-12-09); the route, helper and wire are unchanged.
  class GeometriesController < ApplicationController
    include FileLayerRescues

    # GET /files/:id/geometry (JSON) — the coordinate payload behind the .lbrn2 Measure view.
    #
    # Enqueue-and-report, NOT render-and-wait. Parsing means reading the whole file out of the
    # file layer, and the biggest .lbrn2 files are photo engravings — 24 MB on disk for two shapes —
    # so doing it inline would block a browser request on a multi-megabyte fetch. The job already
    # owns that work, along with the MAX_PREVIEW_BYTES ceiling, the FetchError retry policy, and
    # commit_if_current's version-race guard.
    #
    # Same response shape as Files::ThumbnailsController#index so the client's polling code is a known quantity — INCLUDING
    # never redirecting. The class-level `rescue_from ActiveRecord::RecordNotFound` (FileLayerRescues)
    # branches on request format and answers a plain `get` (html, the default with no Accept header)
    # with a 302 to files_path — right for FilesController#show and Files::BlobsController, which render a page, and wrong here: a JSON
    # poller reading a redirect's body would see neither a status key nor a 404. Caught locally so
    # this action's shape holds regardless of what the caller's Accept header happens to be.
    #
    # LOOKS UP THE EXISTING ROW BEFORE CALLING Enqueue, RATHER THAN CALLING IT UNCONDITIONALLY. This
    # is not the same shape as the upload doors' eager call (LibraryOutput.enqueue_preview, through
    # UploadBatch and Files::UploadsController#update): Enqueue.call resets a
    # `failed` row to "pending" and re-enqueues WHENEVER it is called (documented — "when it
    # previously `failed`"), which is exactly right for a one-shot nudge at upload time and exactly
    # wrong for a passive poll. Calling it on every GET would mean a client polling a permanently
    # broken file (the parse will fail again, unchanged) re-enqueues a doomed render on every poll —
    # the retry storm `Unsupported` exists elsewhere to avoid — and would make the
    # "failed" branch below DEAD CODE, since preview.status could never still read "failed" by the
    # time this method reads it. Reading the row first and only falling through to Enqueue when
    # nothing exists YET for the current content_token — or when the row it found is one whose job
    # was LOST, which `Enqueue.needs_job?` answers (with `retry_failed: false`, never for a failed
    # row) — keeps Enqueue as the one-time trigger for the first render (or a re-render after content
    # genuinely changes, via Enqueue's own staleness check) while leaving a terminal
    # ready/failed/unsupported status alone to be reported as is.
    def show
      node = current_user.nodes.present.find_by!(node_id: params[:id])
      token = FileLayer.current.stat(current_user, node_id: node.node_id)&.content_token
      return render json: { status: "pending" } if token.nil?

      # BOTH STALENESS AXES, ASKED OF `Enqueue` RATHER THAN SPELLED OUT HERE. This lookup exists to
      # stop a poll re-enqueueing a TERMINAL row (see the comment above), but neither an artifact of
      # SUPERSEDED CONTENT nor one made by an OLDER BUILD is terminal — both are stale, and finding
      # either here would serve its payload back unchanged forever. The revision half is the one
      # with a scar: a file's content never has to change for the code that renders it to, which is
      # exactly what happened when the thinning fix deployed — four already-measured files kept
      # serving mangled curves until they were destroyed by hand. Missing the row sends this through
      # Enqueue, which repoints it and re-renders. It also means bumping a revision un-sticks a
      # `failed` row — right, because the code that failed is not the code running now.
      #
      # `kind` IS NAMED ONCE. It used to be written twice — once to look up the revision, once in
      # the `find_by` — with nothing coupling them, so mis-spelling either half made this lookup
      # silently never match (a re-enqueue on every poll, forever) or match on the wrong kind's
      # revision. `#current_thumbnail` (FileViewer, since 2026-10-21) carried the identical three
      # lines, differing only in that string. Note the finder answers WHICH ROW IS CURRENT and nothing more. Both doors
      # now decide whether to enqueue the same way — `Enqueue.needs_job?(…, retry_failed: false)`,
      # which reads `status` only to spot a lost job and to leave a failed one alone — and what
      # differs is what each SAYS once it has: this action answers "pending" whenever it enqueued, and
      # serves a row only as `current_build?`, while `#current_thumbnail` returns the row `call` hands
      # back, which stays `showable?` — `rebuilding`, picture and all — through a renderer-only
      # rebuild. That split is deliberate, and §14h forbids unifying it.
      preview = Maker::Previews::Enqueue.current_preview(user: current_user, node_id: node.node_id,
                                                         name: node.name, version_id: token,
                                                         kind: "geometry")
      # NOTHING CURRENT EXISTS -> TRIGGER A BUILD AND SAY "pending", WITHOUT CONSULTING THE ROW'S
      # STATUS. Enqueue deliberately keeps an artifact visible through a renderer-only rebuild,
      # because a thumbnail is a PICTURE of this same file — blanking it would put a spinner over a
      # correct picture for the whole render (and, before S4-3's page poll, until someone reloaded).
      # Geometry is the opposite on both counts: it is the DATA the client measures and draws from,
      # so an older build's payload is wrong rather than merely old, and this endpoint's client polls,
      # so "pending" costs nothing and resolves itself.
      #
      # THE NEXT POLL IS WHERE THAT USED TO LEAK (F-S08-2). Enqueue stamped the new revision onto the
      # row and left it `ready`, so the poll 250 ms later found a "current" ready row and served the
      # older build's payload until the job ran. The row reads `rebuilding` now, and `current_build?`
      # below is what refuses it.
      #
      # A CURRENT ROW WHOSE JOB WAS LOST IS THE OTHER TRIGGER, and `Enqueue.needs_job?` is what reads
      # its status — only to tell "in flight past STALLED_AFTER" from everything else, never to serve
      # anything (`retry_failed: false` keeps the `failed` branch below reachable). This poll used to
      # answer "pending" over such a row forever; the heal restamps it, so a client polling every 2 s
      # enqueues at most once per window.
      revision = preview && Maker::Previews::Enqueue.revision_for_name(node.name, preview.kind)
      if preview.nil? || Maker::Previews::Enqueue.needs_job?(preview, version_id: token, revision:,
                                                             retry_failed: false)
        Maker::Previews::Enqueue.call(user: current_user, node_id: node.node_id,
                                      name: node.name, version_id: token, kind: "geometry")
        return render json: { status: "pending" }
      end
      # `current_build?`, NEVER `showable?`: this payload is the DATA the Measure view draws from. A
      # ready row whose asset is gone answers "pending" where it once answered "ready" with no URL;
      # measure_controller.js keeps polling on both, so nothing a user sees moved.
      return render json: { status: "ready", url: url_for(preview.asset) } if preview.current_build?

      case preview.status
      when "failed", "unsupported"
        render json: { status: preview.status, error: preview.error }
      else
        render json: { status: "pending" }
      end
    rescue ActiveRecord::RecordNotFound
      head :not_found
    end
  end
end
