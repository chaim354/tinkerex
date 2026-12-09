# Periodic sweep for previews whose node no longer exists. Scheduled from config/recurring.yml.
#
# Weekly: the reaper's grace window is measured in days, so running it more often reclaims nothing
# sooner.
#
# Backend-neutral: a dead node's preview is dead on every backend, so there is no capability to
# gate on.
class DeadNodeReaperJob < ApplicationJob
  queue_as :background

  def perform(grace: Previews::DeadNodeReaper::GRACE, dry_run: false)
    reaped = Previews::DeadNodeReaper.reap_all!(grace:, dry_run:)
    Rails.logger.info("DeadNodeReaperJob #{dry_run ? '[dry-run] would reap' : 'reaped'} " \
                      "#{reaped} preview(s) whose node no longer exists")
    reaped
  end
end
