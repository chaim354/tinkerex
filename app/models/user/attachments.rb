# What is done to all of one user's file attachments at once. A row's own rules, and the vocabulary
# this reads (FileAttachment::ROLE_BY_EXT, FileAttachment.role_for), are FileAttachment's.
module User::Attachments
  extend ActiveSupport::Concern

  # The one owner of "stored roles follow this vocabulary". `role` is written with the row, so a
  # row written before ROLE_BY_EXT learned its extension says `other`. This re-reads this user's
  # `other` rows against today's table and rewrites those it now names, so widening the table needs
  # no data migration. ClassifyAttachmentRolesJob runs it daily; `rake maker:classify_roles` on
  # demand. -> rows rewritten.
  #
  # `other` is the only value it touches: it means "nothing classified this name". Every other value
  # may be a decision (the photo door's `image`, a v1 client's posted role) and is never rewritten.
  # A re-classification or an extension removed from the table still needs a migration.
  #
  # The name is read off the row's own user's node (node_ids are unique per user), and a row whose
  # node is gone drops out of the join. Zero writes in steady state. `update_all` skips the
  # inclusion validation, safe only while every ROLE_BY_EXT value is in ROLES;
  # file_attachment_classify_test.rb asserts every rewritten row still validates.
  def classify_unclassified_attachments!
    unclassified = file_attachments.where(role: "other")
    names = unclassified.joins("JOIN nodes ON nodes.user_id = file_attachments.user_id " \
                               "AND nodes.node_id = file_attachments.node_id")
                        .pluck("file_attachments.id", "nodes.name")
    names.group_by { |_id, name| FileAttachment.role_for(name) }.except("other")
         .sum { |role, rows| unclassified.where(id: rows.map(&:first)).update_all(role:) }
  end
end
