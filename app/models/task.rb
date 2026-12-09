class Task < ApplicationRecord
  belongs_to :user
  belongs_to :taskable, polymorphic: true, optional: true

  STATUSES = %w[todo doing done].freeze

  # One map, with `TASKABLE_TYPES` derived from its keys, so the allowlist and the tenant check's
  # owner lookup cannot disagree. Two separate lists failed open: a type one named and the other
  # did not got no tenant check at all.
  #
  # A map, not `constantize`: a typo then cannot become a NameError on a user request, and the map
  # cannot be extended without supplying a class.
  #
  # Declaration order is load-bearing: `inclusion: { in: TASKABLE_TYPES }` captures the array at
  # declaration time, so this must stay above the validation. Naming the classes here forces their
  # autoload; `bin/rails zeitwerk:check` proves that is safe.
  TASKABLE_OWNERS = {
    "Item"    => Item,
    "Project" => Project
  }.freeze
  TASKABLE_TYPES = TASKABLE_OWNERS.keys.freeze

  validates :title, presence: true
  validates :status, inclusion: { in: STATUSES }
  validates :taskable_type, inclusion: { in: TASKABLE_TYPES }, allow_nil: true
  validate  :taskable_belongs_to_owner, if: -> { taskable_id.present? }

  scope :open, -> { where.not(status: "done") }

  # `completed_at` is derived from `status`, here and nowhere else: a done task carries the moment
  # it became done (kept through later saves, or as handed in by a caller that knows it), and any
  # other status carries none. Every writer just sets the status. Do not derive the stamp in a
  # controller or a tool.
  before_save { self.completed_at = (status == "done" ? completed_at || Time.current : nil) }

  def complete!
    update!(status: "done")
  end

  private

  # Fails closed only for a type that is present. A row with a `taskable_id` and a NULL
  # `taskable_type` is reachable through the v1 API; refusing it would make the row permanently
  # unsaveable (§14d's dangling-id lock). A blank type means no owner, so nothing to leak. Do not
  # chase the half-orphan state from here; this method's job is only not to lock it.
  def taskable_belongs_to_owner
    owner_class = TASKABLE_OWNERS[taskable_type]
    if owner_class.nil?
      return if taskable_type.blank?

      return errors.add(:taskable_type, "is not a valid task owner")
    end

    unless owner_class.exists?(id: taskable_id, user_id: user_id)
      errors.add(:taskable_id, "must reference your own #{owner_class.model_name.element}")
    end
  end
end
