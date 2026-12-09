module Library
  # Periodic reconcile of a scanned library, share or s3. Changes made outside the app (files dropped
  # on the NAS, `aws s3 mv`) surface within the interval: change notification is unreliable over
  # SMB/NFS for other machines' changes, and a bucket says nothing unless asked, so this polls.
  #
  # One job, two observers, one reconciler: Library::Scanner walks a filesystem, Library::S3Observer
  # lists a bucket, and both feed Library::Reconciler, which makes every decision (CLAUDE.md §14b).
  #
  # The backend gate is on .scan_all!, not #perform. `scan_all!` is the schedule, fired on every
  # deployment, so declining there is a real answer. `#perform` is a command naming a user and a root,
  # and a gate there would make an explicit scan silently do nothing.
  #
  # Step order inside #perform is load-bearing: observe and reconcile, then discover projects, then
  # the project-folder intake, then the model catalog, then the "scan finished" stamp. Each step's
  # comment below says why it sits where it does (docs/invariants/project-intake.md,
  # docs/invariants/model-intake.md).
  class ScanJob < ApplicationJob
    queue_as :background

    # The user can be deleted between scan_all!'s fan-out and this running; nothing to scan.
    discard_on ActiveRecord::RecordNotFound

    # One scan per user at a time. The Reconciler assumes sequential passes; two concurrent passes
    # interleave observations with tombstones, which is the state its pairing logic assumes cannot
    # happen. A first pass over a big NAS can outlast the 15-minute interval. Per user, because a global
    # key would serialize every library behind the slowest.
    #
    # :discard, not :block: a blocked scan queues behind the running one and a slow library builds a
    # permanent backlog. The schedule is the retry, and it re-observes the world.
    #
    # duration is the safety valve for a worker that dies mid-scan, not an expected runtime: it must
    # exceed a realistic slow pass or the overlap comes back. The cost is that a hard crash skips this
    # user's scans for up to an hour.
    #
    # The intakes below run with `perform_now`, which concurrency controls never see (they apply at
    # enqueue). That is required: the intake must run inline, after the reconcile (§14f).
    limits_concurrency to: 1, key: ->(args) { args[:user_id] },
                       duration: 1.hour, on_conflict: :discard

    # Deliberately no retry_on and no discard_on for Library::Scanner::UnsafeScan. It is a refusal, not
    # a crash (a missing root, or a pass that would tombstone an implausible share of the library):
    # retrying cannot remount a NAS, and discarding would hide the refusal. It propagates, Solid Queue
    # records one failed execution carrying the message, and the next scheduled run is the retry.

    # `root:` names a share root. It is optional because an s3 library has nothing that may be written
    # here: job arguments persist in the queue database, and an s3 target means a bucket plus
    # credentials. A share path is safe there and tells an operator which root refused.
    #
    # `root:` given scans that root whatever the deployment is; `root:` omitted resolves this
    # deployment's scannable adapter or raises. Neither silently does nothing. The one decline is a
    # queued scan of a root the library folder has since left, and it logs (#stale_root?).
    def perform(user_id:, root: nil)
      user = User.find(user_id)
      # Read the library-folder setting first, so it is pinned for the whole job. The walk uses `root:`,
      # fixed at enqueue, while the intakes write through FileLayer.current, which reads the setting per
      # job; without the pin, a folder change mid-walk would make the intakes write the old library's
      # project folders into the new one. Library::RootChangeJob queues behind this job and scans the
      # new folder. Only a share scan names a root.
      Tinkerex::LibraryRoot.relative if root
      return if stale_root?(root)

      # `new` + `call` rather than `.call`, so #unreadable_dirs is still reachable afterwards.
      observer = root ? Library::Scanner.new(user, root:) : observer_for(user)
      begin
        observer.call
      rescue Library::Scanner::UnsafeScan => e
        # The refusal is recorded for /settings/library and still raised: the failed-jobs row is the
        # operator's report.
        user.update_column(:library_scan_refusal, e.message)
        raise
      end
      warn_unreadable(observer, user)
      discover_projects(user)
      intake_project_folders(user)
      intake_models(user)
      # The only place that says a scan finished; Files::ScansController#show reads it and the page
      # reloads when it moves.
      #
      # Last, because the three steps above are what the reloaded page should show. They are all rescued,
      # so a bug in one still stamps, which is right: the reconcile committed. Not in an `ensure`: on the
      # UnsafeScan path the catalog was never touched and a stamp would claim success.
      #
      # update_columns: a bookkeeping stamp, so no callbacks and no `updated_at` bump. It also clears a
      # recorded refusal.
      user.update_columns(library_scanned_at: Time.current, library_scan_refusal: nil)
    end

    # The one place that decides what may be serialized into the queue (see #perform): a share root
    # path, never an s3 target, whose credentials would then sit in solid_queue_jobs.arguments.
    # Every enqueue goes through here.
    def self.enqueue_for(user)
      adapter = FileLayer.current
      # .to_s because ActiveJob cannot serialize a Pathname (SerializationError at enqueue).
      args = adapter.is_a?(FileLayer::Share) ? { root: adapter.root.to_s } : {}
      perform_later(user_id: user.id, **args)
    end

    # The first account triggers the first scan: scans are enqueued per user, so the boot-time hook has
    # no one to scan for on a fresh install. Called for the first account only by the sign-up form and
    # `bin/rails tinkerex:owner`, and by the first-run confirmation on /settings/library.
    #
    # Deliberately not a User callback: every test that creates a user would then drag in
    # FileLayer.current and a real scan. The gates are the same two scan_all! obeys.
    def self.enqueue_first_for(user)
      return unless FileLayer.current.capabilities.scannable?
      # Not while the library folder is unconfirmed: a fresh share install scans nothing until its owner
      # has said which folder is the library. `.enqueue_for` stays a command and is not gated.
      return if Tinkerex::LibraryRoot.pending?

      enqueue_for(user)
    end

    # The schedule calls this and it fans out per user.
    #
    # The gate asks the adapter a capability, never its class. A class check (`is_a?(Share)`) answers
    # false for any backend it has not heard of, so a new scanned backend would enqueue nothing, raise
    # nothing, and its library would never be indexed. Every adapter must state `scannable:` to build
    # its Capabilities, and this gate obeys whatever it states.
    def self.scan_all!
      return unless FileLayer.current.capabilities.scannable?
      # The same pause as .enqueue_first_for's.
      return if Tinkerex::LibraryRoot.pending?

      User.find_each { |user| enqueue_for(user) }
    end

    # The dispatch, deliberately not the gate, which is why a class check is honest here: an
    # unrecognized adapter yields nil and the caller raises, so a backend that says `scannable: true`
    # but has no observer gets a failed job naming its class, never an empty library.
    #
    # It asks no capability on purpose: the adapter contract test asserts this and `scannable` agree,
    # which only means something if neither is derived from the other. Public for that test. It lives in
    # the job, not on the adapter, because FileLayer is the port and must not reach up into Library::*.
    def self.observer_for(user, adapter)
      case adapter
      when FileLayer::Share then Library::Scanner.new(user, root: adapter.root)
      when FileLayer::S3    then Library::S3Observer.new(user, adapter:)
      end
    end

    private

    # A scan queued before the library folder changed must not run on the old folder. The semaphore
    # shared with Library::RootChangeJob stops one running during a change; this stops one queued
    # before it from running after. Only queued jobs are judged (`enqueued_at` is nil for perform_now),
    # so a command still scans the root it names.
    def stale_root?(root)
      return false if root.nil? || enqueued_at.nil?

      changed = Tinkerex::LibraryRoot.changed_at
      return false if changed.nil? || enqueued_at >= changed

      current = FileLayer.current
      return false unless current.is_a?(FileLayer::Share) && current.root.to_s != root

      Rails.logger.warn("Library::ScanJob: discarding a scan of #{root} queued before the library " \
                        "folder changed to #{current.root}")
      true
    end

    def observer_for(user)
      adapter = FileLayer.current
      observer = self.class.observer_for(user, adapter)
      return observer if observer

      # Two different mistakes with different fixes, and neither may be a silent no-op.
      raise ArgumentError,
            if adapter.capabilities.scannable?
              "#{adapter.class} says it is scannable but Library::ScanJob has no observer for " \
              "it — add one to .observer_for. (Refusing loudly rather than skipping: a scan " \
              "that silently does nothing is indistinguishable from an empty library, which is " \
              "the exact bug this job's gate shipped in Phase 3.)"
            else
              "#{adapter.class} is not a scanned backend (its catalog does not come from " \
              "polling a store), so there is nothing for a scan to do. Chunk-mode libraries " \
              "are maintained by the sync engine's changelog. Pass root: to scan a share " \
              "directory explicitly."
            end
    end

    # The operator signal for a half-mounted NAS when the mass-deletion guard does not trip: a small
    # unreadable subtree stays under the threshold, so the scan succeeds with those files excluded.
    # (On the UnsafeScan path the refusal message already names them.)
    def warn_unreadable(scanner, user)
      dirs = scanner.unreadable_dirs
      return if dirs.empty?

      Rails.logger.warn(
        "Library::ScanJob: #{dirs.size} directories were unreadable for user #{user.id} and " \
        "their contents are EXCLUDED from the library " \
        "(#{dirs.first(3).map(&:inspect).join(', ')}#{'...' if dirs.size > 3}). " \
        "Is the share fully mounted?"
      )
    end

    # Strictly after the reconcile: discovery reads names and parentage, and a folder the Scanner has
    # not settled gives a wrong answer. Before the project intake, so a discovered project's loose files
    # are filed in the same pass rather than the next.
    #
    # This ordering does not protect the model catalog from a not-yet-adopted project folder, and
    # cannot, since discovery is capped. The catalog protects itself by treating every folder discovery
    # owns by position as claimed (Model::Intake.claimed_folders). Pinned by DiscoveryOrderTest.
    #
    # Calls the job, not Project::Discovery: the service logs nothing, so the job is the only place a
    # run is written down. Its limits_concurrency cannot discard a perform_now, and its #chain_intake
    # declines on a scannable backend, so this cannot enqueue a second, unsequenced filer.
    #
    # Rescued: the reconcile above has committed, so a discovery bug must not read in the failed-jobs
    # table as a library that did not index.
    def discover_projects(user)
      ProjectDiscoveryJob.perform_now(user_id: user.id)
    rescue StandardError => e
      Rails.logger.error("Library::ScanJob: the reconcile SUCCEEDED but project discovery " \
                         "failed for user #{user.id}: #{e.class}: #{e.message}")
    end

    # The project-folder intake runs here, inline and strictly after the reconcile, as a correctness
    # constraint (§14f). If it moved a file after the Scanner captured its observations, the Reconciler
    # would pair the node back to its old path by (content_hash, size) while the bytes sit at the new
    # one, and a download in that window gets a terminal 404 rather than a retryable 503.
    # ProjectIntakeJob's own schedule declines on scannable backends for the same reason.
    #
    # A job orchestrating this is not the inversion .observer_for refuses: that is about an adapter
    # reaching into the catalog layer, and a job is the top level.
    #
    # Calls the job, not Project::Intake, so share/s3 get the same operator log lines
    # (ProjectIntakeJob#report, the only record of what a sweep did) as chunk_remote's schedule.
    #
    # Rescued, and only around this call: there is no transaction, the reconcile has committed, and an
    # intake bug must not read as a library that did not index. The rescue must never wrap
    # observer.call, whose UnsafeScan has to reach the failed-jobs table.
    def intake_project_folders(user)
      ProjectIntakeJob.perform_now(user_id: user.id)
    rescue StandardError => e
      Rails.logger.error("Library::ScanJob: the reconcile SUCCEEDED but the project-folder " \
                         "intake failed for user #{user.id}: #{e.class}: #{e.message}")
    end

    # Strictly after the project intake, and the order is load-bearing twice. After the reconcile
    # because the catalog reads paths. After the project intake because the intake moves files, and the
    # model a file belongs to is decided by the nearest shelf above it: cataloguing a loose file at a
    # top-level project root first makes it a one-file model, and the intake then refuses to move it,
    # so it stays there for good. Pinned for the `Projects/` case by scan_job_test.rb's
    # IntakeOrderTest; docs/invariants/model-intake.md has the rule.
    #
    # Calls the job, not Model::Intake, because the service logs nothing and the job is the only place a
    # run or a MAX_MODELS refusal is written down. Its limit cannot discard a perform_now.
    def intake_models(user)
      ModelIntakeJob.perform_now(user_id: user.id)
    rescue StandardError => e
      # A catalog failure must not fail the scan, whose work was done before this ran.
      Rails.logger.error("Library::ScanJob: the reconcile SUCCEEDED but the model catalog " \
                         "failed for user #{user.id}: #{e.class}: #{e.message}")
    end
  end
end
