module Previews
  # Repair sweep: enqueue a thumbnail for every live file that has no preview the read path would
  # serve, meaning no row at all or a row at superseded content or an older renderer revision.
  # `Enqueue` creates or repoints either way.
  #
  # It asks `Enqueue.needs_job?`, the question every read door asks, of the batch's own rows. Do
  # not replace that with a hand-kept comparison of plucked columns: such a copy drifts from the
  # predicate (missing renderer bumps or stalled rows) and the sweep then reports 0 over files the
  # pages treat as missing.
  #
  # `retry_failed: false`, the read doors' policy: a `failed` row is served (as the failed badge),
  # so retrying it here would answer a different question than the pages do.
  #
  # Thumbnails only, deliberately. Geometry payloads are built on demand by a polling client
  # (`Files::GeometriesController#show`); sweeping them would render measurement data for every
  # measurable file whether or not anyone measures it. A thumbnail is what the file list draws.
  #
  # A sweep is needed because a scan cannot repair a backlog: files it considers `unchanged?` are
  # skipped without being re-read, which is what keeps a large archive cheap. Always go through
  # `Enqueue`, which writes both staleness axes before `perform_later`, never straight to
  # `GeneratePreviewJob.perform_later`: the job's `commit_if_current` would compare the row to
  # itself and land new bytes on a row claiming the old revision.
  #
  # It never touches an `unsupported` row for the current content and current revision; that is
  # present and terminal.
  #
  # Backend-neutral: the token comes from `FileLayer#stat_all`, which costs no filesystem or
  # network I/O on any backend. Idempotent: a second run finds the first run's rows.
  module MissingBackfill
    module_function

    BATCH = 500
    KIND = "thumbnail".freeze

    # Returns the number of previews enqueued (or, under `dry_run`, that WOULD be enqueued).
    def call(user: nil, dry_run: false)
      (user ? [ user ] : User.all.to_a).sum { |u| backfill(u, dry_run:) }
    end

    # `dry_run` exists because a renderer bump makes every file of that format eligible at once,
    # and an operator deserves the number before a full-library re-render. Deliberately not capped
    # (unlike `Project::Intake::MAX_MOVES`): doing all of them is the task.
    def backfill(user, dry_run: false)
      count = 0
      # `present` keeps tombstones out of the batch; it is not what keeps a deleted file from
      # sprouting a preview. `stat_all` omits one, and the token check below acts on that.
      user.nodes.present.where(kind: "file").find_in_batches(batch_size: BATCH) do |nodes|
        ids  = nodes.map(&:node_id)
        info = FileLayer.current.stat_all(user, node_ids: ids)
        # A missing node is an absent key from stat_all, never a raise, so `info[id]` may be nil
        # for a row tombstoned since the batch was read: a skip, not an error.
        #
        # The batch's own rows for `needs_job?`, in one query per batch; per node would be N+1.
        # One row per (user, node, kind), so `index_by` loses nothing.
        rows = user.previews.where(kind: KIND, node_id: ids).index_by(&:node_id)

        nodes.each do |node|
          token = info[node.node_id]&.content_token
          next if token.blank?

          # Resolved from the renderer, not a constant: the current revision depends on the file's
          # extension, so there is no single value to compare a batch against.
          #
          # A name nothing renders is skipped here: `revision_for_name` answers BASE_REVISION for
          # it, so it would read as stale on every run and the dry run would never reach zero.
          renderer = Previews::Registry.for_filename(node.name)
          next if renderer.nil?

          revision = Previews::Enqueue.revision_for(renderer, KIND)
          next unless Previews::Enqueue.needs_job?(rows[node.node_id], version_id: token,
                                                          revision:, retry_failed: false)

          count += 1
          next if dry_run

          Previews::Enqueue.call(user:, node_id: node.node_id,
                                        name: node.name, version_id: token, kind: KIND)
        end
      end
      count
    end
  end
end
