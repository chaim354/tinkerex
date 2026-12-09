# Periodic sweep for attachment rows pointing at a node the library no longer has. Scheduled from
# config/recurring.yml.
#
# Daily, where DeadNodeReaperJob is weekly: both wait out the same grace window, but a stale preview
# is invisible while a stale attachment is still visible to the user through the v1 API.
#
# Backend-neutral: a dead node is dead on every backend, so there is no capability to gate on.
class AttachmentReaperJob < ApplicationJob
  queue_as :background

  def perform(grace: FileAttachment::Reaper::GRACE, dry_run: false)
    reaped = FileAttachment.reap_all!(grace:, dry_run:)
    Rails.logger.info("AttachmentReaperJob #{dry_run ? '[dry-run] would reap' : 'reaped'} " \
                      "#{reaped} attachment(s)/cover(s) whose node no longer exists")
    reaped
  end
end
