# One file as a release saw it. `node_id` is a soft arrow into `nodes`: a file deleted, moved or
# overwritten after the release keeps this row, and the panel compares `content_token` against
# what the port reports now to say "changed since".
#
# `path` is the folder-relative path at release time and is deliberately not re-derived:
# rebuilding it from the catalog would silently rewrite history every time a maker tidies up.
class ReleaseFile < ApplicationRecord
  belongs_to :user
  belongs_to :release, foreign_key: :release_id

  validates :node_id, presence: true
  validates :name, presence: true

  # "changed" / "gone" / nil, asked of what the port reports now. `info` is this node's entry in
  # the panel's one `stat_all`, so nil means an absent key (§14a): the file is no longer in the
  # library.
  #
  # One definition, so the private and public pages cannot disagree. A token nil at snapshot time
  # and nil now is unchanged: the port reported the same thing twice.
  def state_against(info)
    return "gone" if info.nil?

    info.content_token == content_token ? nil : "changed"
  end
end
