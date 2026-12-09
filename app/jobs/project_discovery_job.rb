# The scheduled half of Project::Discovery. Mirrors ModelIntakeJob and ProjectIntakeJob; read
# those before changing this one.
class ProjectDiscoveryJob < ApplicationJob
  queue_as :background

  # The user can be deleted between the fan-out and this running; nothing to sweep.
  discard_on ActiveRecord::RecordNotFound

  # One sweep per user at a time. projects has a unique index on (user_id, slug) but none on
  # folder_node_id, so two concurrent sweeps would both see one folder unclaimed and mint
  # `desk-lamp` and `desk-lamp-2` for the same node. :discard because the 15-minute schedule is the
  # retry, and it re-reads the world.
  #
  # This limit covers only the `sweep_all!` path (chunk_remote): Solid Queue checks it at enqueue,
  # and Library::ScanJob calls this job with `perform_now`. On share/s3 the race is closed by
  # Library::ScanJob's own `limits_concurrency`. Do not delete either as redundant: they cover
  # disjoint paths.
  limits_concurrency to: 1, key: ->(args) { args[:user_id] },
                     duration: 15.minutes, on_conflict: :discard

  # `cap:` is the request path's knob: Projects::ScansController runs this synchronously inside a
  # POST and passes EAGER_MAX_PROJECTS. Everyone else passes none and gets MAX_PROJECTS.
  def perform(user_id:, cap: nil)
    user = User.find(user_id)
    run = user.discover_projects(cap:)
    if run.created.positive? || run.status == :capped
      Rails.logger.info("ProjectDiscoveryJob: user #{user.id} created #{run.created} " \
                        "of #{run.candidates} candidates, status #{run.status}")
    end
    chain_intake(user) if run.created.positive?
    run
  end

  # The gate is here, not in #perform: on a scannable backend Library::ScanJob runs discovery
  # itself, after the reconcile, and a second caller would adopt folders the reconcile has not
  # settled. It asks a capability rather than a class, because a class check answers false for the
  # next backend and silently never runs.
  def self.sweep_all!
    return if FileLayer.current.capabilities.scannable?

    User.find_each { |user| perform_later(user_id: user.id) }
  end

  private

  # Without this a chunk_remote user waits a second 15-minute tick before a newly adopted folder's
  # files are attached and filed.
  #
  # The !scannable? gate is not optional. On share/s3 Library::ScanJob sequences discovery, intake
  # and catalog inside one perform; a second, unsequenced filer can move a file after the Scanner
  # captured its observations, and the reconcile then pairs the node back to its old path while the
  # bytes sit at the new one, so a download gets a terminal 404 (§14f).
  #
  # A trigger, not a second copy of the policy: it only makes the one sweep happen sooner, and
  # ProjectIntakeJob's limits_concurrency collapses duplicates. Best-effort: discovery has already
  # committed its rows and must not fail because the follow-on could not be enqueued.
  def chain_intake(user)
    return if FileLayer.current.capabilities.scannable?

    ProjectIntakeJob.perform_later(user_id: user.id)
  rescue StandardError => e
    Rails.logger.warn("ProjectDiscoveryJob: created projects for user #{user.id} but " \
                      "could not enqueue the intake: #{e.class}: #{e.message}")
  end
end
