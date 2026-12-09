module Previews
  # The one idempotent entry point the "bytes landed" seams call (web upload, scan).
  # Finds-or-creates the (node, kind) Preview and enqueues GeneratePreviewJob when `needs_job?`
  # says so. Returns the Preview, or nil for a name no renderer handles, so the table is not
  # littered with rows that can only ever be `unsupported`.
  #
  # One row per (node, kind), repointed as content moves, never one per version: nothing reads a
  # superseded preview, so a row per version only leaks. ActiveStorage purges the replaced blob.
  #
  # A content repoint sets `pending`: the row still holds the previous render until the job
  # finishes, and only a `showable?` row shows an image, so the user sees a spinner rather than
  # the old picture labelled as the new content. A renderer repoint writes `rebuilding` instead;
  # see `call`.
  #
  # `V1::PreviewsController#create` shares all of this except `skip_unrenderable:`. Not a
  # controller concern and not sync-coupled: callable from a controller, a service or a scan loop.
  module Enqueue
    module_function

    # What a renderer that declares no revision is taken to be, and what pre-existing artifacts
    # were stamped. A renderer invalidates its cache only by bumping past this.
    BASE_REVISION = 1

    # How long an in-flight row is believed when it claims a job is coming.
    #
    # `pending`, `processing` and `rebuilding` (`Preview::IN_FLIGHT`) assert that a job exists
    # elsewhere. Without this window a lost job wedges its row forever: every other status has a
    # way back, these do not. The heal is reached only through `needs_job?`, so every door that
    # already holds a row must ask `needs_job?` itself rather than only "is this row current?".
    #
    # A window, not a bare "in flight -> re-enqueue", because `ThumbnailMap`'s backfill asks this
    # of every row on every Files render: without one every spinner would enqueue a duplicate job
    # on every load. 15 minutes is far beyond any render plus queue wait.
    #
    # A duplicate enqueue is safe, which is why a heuristic is acceptable: the job is idempotent and
    # `commit_if_current` compares both staleness axes before writing.
    STALLED_AFTER = 15.minutes

    # Both policy kwargs default, so eager callers pass neither.
    #
    # `skip_unrenderable: false` is `V1::PreviewsController#create`'s policy: an API client polls,
    # so it needs a row even for a name no renderer handles.
    #
    # `retry_failed:` is passed through to `needs_job?`: an eager seam retries a `failed` render
    # (the bytes just landed), a door a user opens repeatedly never does (files-preview.md).
    #
    # With a nil renderer the row is still coherent: `revision_for(nil, kind)` is BASE_REVISION,
    # the column default. The job still runs and writes the terminal `unsupported` itself, the
    # only place that can tell "no renderer for this type" from "toolchain missing on this box".
    def call(user:, node_id:, name:, version_id:, kind: "thumbnail", skip_unrenderable: true,
             retry_failed: true)
      renderer = Previews::Registry.for_filename(name)
      return nil if renderer.nil? && skip_unrenderable

      revision = revision_for(renderer, kind)
      preview  = user.previews.find_or_initialize_by(node_id:, kind:)
      return preview unless needs_job?(preview, version_id:, revision:, retry_failed:)

      content_moved = preview.version_id != version_id
      # A viewer preview of content that has moved on shows geometry that no longer exists, so
      # the row goes back to the renderer.
      preview.source = "renderer" if content_moved
      rebuilt       = preview.renderer_revision != revision
      stalled       = stalled?(preview)
      preview.version_id = version_id
      preview.renderer_revision = revision
      # Blank only when the content moved; the two staleness axes deserve different answers.
      #
      # `pending` keeps a picture of the previous content from being labelled as this file. A
      # renderer bump is not that case: the stored picture still depicts this file, so blanking it
      # would put a spinner over a correct picture for the whole render.
      #
      # A renderer bump on a row with a picture is `rebuilding`, never `ready` left alone: `ready`
      # would claim the asset is the build these coordinates name, and the Measure poll would serve
      # an older build as current. `rebuilding` is `showable?` (the picture stays up) but not
      # `current_build?` (measuring surfaces wait), and it is in `IN_FLIGHT`, so a lost rebuild
      # heals. A row with no picture to keep goes `pending`.
      #
      # The job is safe either way: `commit_if_current` compares both axes, written here before
      # the enqueue, so a run under an older revision cannot stamp this row.
      if preview.new_record? || content_moved || preview.failed?
        preview.status = "pending"
      elsif rebuilt
        preview.status = preview.showable? ? "rebuilding" : "pending"
      end
      # Restamp a healed row, or the heal repeats on every caller forever: `save!` on an otherwise
      # unchanged record leaves `updated_at` alone, so the row would still read as stalled.
      # Assigning it by hand forces the write.
      preview.updated_at = Time.current if stalled
      preview.save!
      GeneratePreviewJob.perform_later(preview.id, filename: name)
      preview
    end

    # Does this row need a job? The one transition table: `call` answers by it, and so must every
    # door that already holds a row.
    #
    #   no row, or one never saved                       -> true  (there is nothing to show)
    #   a `viewer` row, asked with no content token      -> false (nothing says it is stale)
    #   content moved since it was built                 -> true  (whatever its status says)
    #   a `viewer` row at the current content            -> false (the maker's choice stands)
    #   renderer moved since it was built                -> true  (whatever its status says)
    #   `failed` at current coordinates                  -> `retry_failed`
    #   in flight (`IN_FLIGHT`) for over STALLED_AFTER   -> true  (its job is not coming)
    #   anything else                                    -> false
    #
    # The two coordinates are independent: `version_id` asks "made from the current content?",
    # `renderer_revision` "made by the current code?". A `viewer` row (`Preview::SOURCES`) answers
    # only the first, since no renderer built it.
    #
    # `retry_failed:` is required, not defaulted: an eager seam must retry and a door a user opens
    # repeatedly must not, or a broken render is re-queued on every view. Forgetting raises.
    #
    # Not `current_preview?` with status folded in: that answers which row is current and stays
    # status-blind (§14h); this answers what a caller holding a row must do.
    def needs_job?(preview, version_id:, revision:, retry_failed:)
      return true if preview.nil? || preview.new_record?
      # A caller that names no content cannot call a viewer row stale. The v1 API accepts a POST
      # with no `version_id`, and nil would read as a content change, handing the maker's chosen
      # picture back to the renderer for good.
      return false if preview.viewer? && version_id.blank?
      return true if preview.version_id != version_id
      # The maker's choice outranks a renderer upgrade: same content, so no job.
      return false if preview.viewer?
      return true if preview.renderer_revision != revision
      return retry_failed if preview.failed?

      stalled?(preview)
    end

    # A saved row that has claimed a job for longer than STALLED_AFTER. `persisted?` first: an
    # unsaved row has no `updated_at` to compare.
    def stalled?(preview)
      preview.persisted? && preview.in_flight? && preview.updated_at < STALLED_AFTER.ago
    end

    # The revision a renderer claims for one kind, or BASE_REVISION when it claims none.
    #
    # Asked of the renderer rather than held in a table here, so the number lives beside the code
    # whose output it describes.
    #
    # Per kind, not per renderer: Lbrn2 produces a thumbnail and a geometry payload, and bumping
    # one must not silently re-render the other across the whole library.
    def revision_for(renderer, kind)
      return BASE_REVISION unless renderer.respond_to?(:payload_revision)

      renderer.payload_revision(kind) || BASE_REVISION
    end

    # The same answer, for a caller that holds a filename rather than a renderer — the shape a
    # controller has when deciding whether a row it already found is worth serving.
    def revision_for_name(name, kind)
      renderer = Previews::Registry.for_filename(name)
      renderer.nil? ? BASE_REVISION : revision_for(renderer, kind)
    end

    # Which stored row counts as current for a file: the read-path counterpart of `call`'s
    # staleness test, as a query (`current_preview`, one node) and a predicate
    # (`current_preview?`, rows already loaded).
    #
    # Both axes, one definition: content (`version_id`) and code (`renderer_revision`). Every
    # reader must check both; a copy missing the revision half serves stale output.
    #
    # `kind` is named once. Picking the revision and the `find_by` from two spellings lets one half
    # be wrong silently, and the revision half would stay green while the per-kind revisions
    # happen to be equal.
    #
    # Do not fold `status` into either. `#current_thumbnail` serves a `rebuilding` artifact
    # (`showable?`), while `Files::GeometriesController` serves only `current_build?`. Same
    # mechanism, opposite right answers (§14h); each door asks the row's own predicates.
    #
    # The revision half is asked in Ruby (`revision_current?`), not in the `find_by`, because a
    # `viewer` row is current at any revision. The key is (user, node, kind), so the lookup returns
    # at most one row either way.
    def current_preview(user:, node_id:, name:, version_id:, kind:)
      return nil if name.blank? || version_id.blank?

      row = user.previews.find_by(node_id:, kind:, version_id:)
      row if row && revision_current?(row, name)
    end

    # The same rule against a row already in memory. `kind` comes off the row itself, so the two
    # members cannot disagree about it.
    #
    # Both blank guards are load-bearing:
    #
    # `version_id.blank?`: `previews.version_id` is nullable and really is written nil (the v1
    # API). Without the guard `nil == nil` would serve that row as the current thumbnail of a node
    # with no content.
    #
    # `name.blank?`: `revision_for_name(nil, kind)` answers BASE_REVISION, the column default, so
    # a revision-1 row would be judged current for an unknown file. No current caller reaches it,
    # which is exactly why deleting it would turn nothing red. Leave it.
    def current_preview?(preview, name:, version_id:)
      return false if name.blank? || version_id.blank?

      preview.version_id == version_id && revision_current?(preview, name)
    end

    # A viewer row is current at any renderer revision; a rendered one only at this build's.
    def revision_current?(preview, name)
      preview.viewer? || preview.renderer_revision == revision_for_name(name, preview.kind)
    end
  end
end
