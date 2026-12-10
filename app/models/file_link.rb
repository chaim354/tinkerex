# One file's tie to another. Which way each kind points is spelled once here so no door can
# invert one:
#
#   derived_from — from the derived file (an SVG export, a generated 3MF) to its source (the
#                  .lbrn2, the .scad). "This came from …" sits on the derived file's page.
#   photo_of     — from the photograph to the file it depicts. "Photos of this file" sits on the
#                  depicted file's page.
#
# Both columns are bare node_id strings with no foreign key; liveness is answered at read time by
# `nodes.present`, never by the row (§14a). A link to a tombstone is hidden at once and destroyed
# by FileAttachment::Reaper once the undo window closes (Node::Dead owns that rule).
#
# No ownership validation on either node, on purpose: like Note, FileAttachment, Preview and
# ReleaseFile, ownership is checked at the door. A validation here would run on every save and
# refuse the row once either file was tombstoned, the ordinary state this table must survive
# (§14d's dangling-id lock).
class FileLink < ApplicationRecord
  KINDS = %w[derived_from photo_of].freeze

  belongs_to :user

  validates :from_node_id, :to_node_id, presence: true
  enum :kind, KINDS.index_with(&:itself), validate: true
  validate :not_a_self_link

  # Both directions in one predicate: the file page needs both, in one query. Both halves are
  # indexed.
  scope :touching, ->(node_id) { where("from_node_id = :n OR to_node_id = :n", n: node_id) }

  private

  # A file linked to itself is a misclick, and the unique index cannot refuse it. A validation
  # rather than a door check so the three write doors share one copy.
  def not_a_self_link
    return if from_node_id.blank? || from_node_id != to_node_id

    errors.add(:to_node_id, "can't be the same file")
  end
end
