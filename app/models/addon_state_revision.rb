# One immutable snapshot of a saved state's params. A later save appends revision N+1 rather than
# rewriting this one.
#
# `attr_readonly` is what refuses the rewrite, not the schema. On a persisted row, assignment and
# `update`/`update!` raise `ActiveRecord::ReadonlyAttributeError`; `update_column(s)` also refuse,
# but with the parent class `ActiveRecord::ActiveRecordError`, so a rescue of the subclass will not
# catch them. Create is unaffected. `created_at` is deliberately not listed: it is only a display
# date.
#
# It does not catch `update_all` or raw SQL, which never instantiate a record.
#
# The missing `updated_at` column enforces nothing; it only means a bypassed edit has no timestamp
# to bump that would make it look like an ordinary save.
class AddonStateRevision < ApplicationRecord
  belongs_to :addon_state

  attr_readonly :addon_state_id, :revision, :data

  validates :revision, presence: true, numericality: { only_integer: true, greater_than: 0 }
end
