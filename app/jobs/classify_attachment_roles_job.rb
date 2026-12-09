# The daily run of FileAttachment.classify_unclassified! for every user: keeps stored attachment
# roles following ROLE_BY_EXT as it widens, without a data migration each time. Scheduled from
# config/recurring.yml; `rake maker:classify_roles` is the same run on demand.
#
# Its own job rather than a loop inside AttachmentReaperJob: the reaper destroys rows pointing at a
# dead node, this one re-labels live rows.
#
# Backend-neutral, so no gate: DB-only, and `nodes` carries every file's name on every backend.
class ClassifyAttachmentRolesJob < ApplicationJob
  queue_as :background

  def perform
    classified = User.find_each.sum do |user|
      FileAttachment.classify_unclassified!(user)
    rescue StandardError => e
      # One user's failure must not stop the sweep for everyone else.
      Rails.logger.error("ClassifyAttachmentRolesJob: user #{user.id} failed: " \
                         "#{e.class}: #{e.message}")
      0
    end
    Rails.logger.info("ClassifyAttachmentRolesJob classified #{classified} attachment role(s) " \
                      "stored as other that the vocabulary now names")
    classified
  end
end
