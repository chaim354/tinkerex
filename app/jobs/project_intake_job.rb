# Periodic project-folder intake: attach what is under each project folder, file what is loose at
# its root. Scheduled from config/recurring.yml. Rules: docs/invariants/project-intake.md (§14f).
#
# The schedule is for chunk_remote only, decided in .sweep_all!. On share/s3 Library::ScanJob runs
# the intake at the end of its own #perform, strictly after the reconcile; a second, scheduled
# caller could move a file after the Scanner captured its observations, and the reconcile would
# pair the node back to a path with no bytes.
#
# The gate is on the fan-out, not on #perform: `sweep_all!` is the schedule, while #perform is a
# command, and a `return unless` there would make an explicit run silently do nothing. It asks a
# capability rather than a class, because a class check answers false for the next backend and
# silently never runs.
class ProjectIntakeJob < ApplicationJob
  queue_as :background

  # The user can be deleted between the fan-out and this running; nothing to sweep.
  discard_on ActiveRecord::RecordNotFound

  # One sweep per user at a time: two concurrent sweeps would both decide to file the same loose
  # file, and the loser's move runs against a node the winner already moved. :discard because the
  # 15-minute schedule is the retry.
  #
  # The limit applies only at enqueue, and that is required: Library::ScanJob runs the intake with
  # `perform_now` (it must run inline, after the reconcile), and the eager nudge calls
  # Project::Intake directly. duration is one schedule tick of cover for a crashed worker; a sweep
  # is capped work.
  limits_concurrency to: 1, key: ->(args) { args[:user_id] },
                     duration: 15.minutes, on_conflict: :discard

  def perform(user_id:)
    user = User.find(user_id)
    run = user.intake_projects
    report(run, user)
    run
  end

  def self.sweep_all!
    return if FileLayer.current.capabilities.scannable?

    User.find_each { |user| perform_later(user_id: user.id) }
  end

  # How long a nudge waits before sweeping: long enough for the rest of a device's batch to land,
  # short enough that dropped-in files visibly get filed.
  NUDGE_DELAY = 30.seconds

  # The device-push nudge, so a file arriving from a device does not wait for the 15-minute sweep.
  #
  # It enqueues rather than sweeps: a device sync can land hundreds of files, and this job's
  # `limits_concurrency` collapses their enqueues into one sweep after the batch settles. Only the
  # sweep is deduplicated, not the enqueues; the discarded job rows are reclaimed by Solid Queue's
  # finished-jobs cleanup. Duplicate enqueues are left alone on purpose: removing them would mean
  # asking the queue what is scheduled, which couples this to Solid Queue's schema.
  #
  # Only for a file that landed at a project folder's root: a file deeper down is already where
  # someone put it (§14f, root is the inbox).
  #
  # Best-effort: nothing here may fail the work a device is waiting on.
  def self.nudge(user:, node:)
    return if node.nil? || node.parent_node_id.blank?

    nudge_parents(user:, parent_node_ids: [ node.parent_node_id ])
  end

  # The set-shaped form, for a caller that applies a whole page of nodes at once
  # (FileLayer::ChunkRemote::ChangelogSync): one query for the batch instead of one per node.
  #
  # Not another filing door: nothing here decides where a file goes, it only makes the one sweep
  # happen sooner (§14f). Best-effort: a pull that has written its cursor must not fail because a
  # nudge could not be enqueued.
  def self.nudge_parents(user:, parent_node_ids:)
    ids = Array(parent_node_ids).compact_blank.uniq
    return if ids.empty?
    return unless user.projects.where(folder_node_id: ids).exists?

    set(wait: NUDGE_DELAY).perform_later(user_id: user.id)
  rescue StandardError => e
    Rails.logger.warn("ProjectIntakeJob.nudge failed for user #{user.id}: " \
                      "#{e.class}: #{e.message}")
  end

  private

  # The log is the only record of what was filed; nothing else persists it. One line per project
  # that did something, so the steady state is silent.
  def report(run, user)
    if run.status == :refused_too_many_moves
      Rails.logger.warn("ProjectIntakeJob: attached, but REFUSED to file " \
                        "#{run.inbox_total} loose files for user #{user.id} — over the " \
                        "#{run.cap} cap. Inspect with `DRY_RUN=1 rake projects:organize`, then " \
                        "run `rake projects:organize` (it lifts the cap) or raise " \
                        "PROJECT_ORGANIZE_MAX_MOVES.")
    end

    run.results.each do |project, result|
      next if result.attached.zero? && result.moved.zero? && result.skipped.zero?

      Rails.logger.info("ProjectIntakeJob #{project.slug}: attached #{result.attached}, " \
                        "filed #{result.moved}, left #{result.skipped}")
    end
  end
end
