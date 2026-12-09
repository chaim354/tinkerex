# The scheduled half of Model::Intake. Mirrors ProjectIntakeJob, which explains each decision:
# read it before changing this one.
class ModelIntakeJob < ApplicationJob
  queue_as :background

  # The user can be deleted between the fan-out and this running; nothing to sweep.
  discard_on ActiveRecord::RecordNotFound

  # One sweep per user at a time, and a dropped tick is better than a backlog: the 15-minute
  # schedule is the retry, and it re-reads the world rather than replaying a stale verdict.
  limits_concurrency to: 1, key: ->(args) { args[:user_id] },
                     duration: 15.minutes, on_conflict: :discard

  def perform(user_id:)
    user = User.find(user_id)
    run = user.catalogue_models
    if run.created.positive? || run.status == :capped
      Rails.logger.info("ModelIntakeJob: user #{user.id} created #{run.created}, " \
                        "attached #{run.attached}, status #{run.status}")
    end
    run
  end

  # The gate is here, not in #perform: on a scannable backend Library::ScanJob runs the intake
  # itself, strictly after the reconcile. A second caller would catalogue paths the reconcile has
  # not settled yet.
  def self.sweep_all!
    return if FileLayer.current.capabilities.scannable?

    User.find_each { |user| perform_later(user_id: user.id) }
  end
end
