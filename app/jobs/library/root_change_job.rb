module Library
  # What a library-folder change enqueues, one per user. Waits for any running scan, optionally
  # starts the catalog over (Library::Reset), then scans the new folder inline.
  #
  # `group: "Library::ScanJob"` makes this job share Library::ScanJob's semaphore for the same user
  # (Solid Queue keys are "<group>/<key>"), so a reset never runs underneath a scan and no scan
  # starts underneath a reset. `on_conflict: :block` where the scan says :discard: a queued scan only
  # repeats the running one, but a change must happen. Pinned by concurrency_limits_test.rb.
  #
  # The scan runs inline, not enqueued: Solid Queue releases the semaphore only when this job
  # finishes, so an enqueued scan would meet this job's lock and be discarded. perform_now bypasses
  # enqueue-time controls.
  #
  # Share only, and checked before the reset: on chunk_remote `nodes` is the sync server's mirror
  # (§14a), and on s3 a wiped catalog is re-minted with new node_ids, so a reset there would destroy
  # what no folder change asked about.
  #
  # No rescue: an UnsafeScan here is the mass-deletion guard refusing a switch onto a different
  # library. Library::ScanJob records it for /settings/library; this job's failed execution is the
  # operator's report.
  class RootChangeJob < ApplicationJob
    queue_as :background
    discard_on ActiveRecord::RecordNotFound

    limits_concurrency to: 1, key: ->(args) { args[:user_id] }, group: "Library::ScanJob",
                       duration: 1.hour, on_conflict: :block

    def perform(user_id:, start_over: false)
      user = User.find(user_id)
      return unless Tinkerex::LibraryRoot.share?

      user.reset_library_catalog! if start_over
      Library::ScanJob.perform_now(user_id: user.id, root: FileLayer.current.root.to_s)
    end
  end
end
