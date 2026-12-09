# One saved addon "thing": structured `data` (the addon's own shape, for reload) plus a tied
# bundle of output files (`files`, each a library node with a role). Every addon persists the
# same way through this one model — nothing here is addon-specific.
class AddonState < ApplicationRecord
  belongs_to :user
  # The latest save's files first, in the order that save listed them, then rows earlier saves
  # left. A save that emits a differently-named file leaves the previous row in place
  # (Addons::LibraryOutput#upsert_file!), so `position` repeats across saves; `revision: :desc`
  # puts the current outputs at `files[0]`, where the bundles look.
  # Tools::AddonsController#latest_output_folder spells the same order in SQL; keep the two alike.
  #
  # `:id` is the last tiebreak because backfilled rows can tie on (revision, position). No test can
  # pin it (SQLite returns ties in rowid order anyway); it guards against a planner that reorders.
  has_many :files, -> { order(revision: :desc, position: :asc, id: :asc) },
           class_name: "AddonFile", dependent: :destroy

  # Oldest-first here; the endpoint that serves it reverses for readers.
  has_many :revisions, -> { order(:revision) }, class_name: "AddonStateRevision",
           foreign_key: :addon_state_id, dependent: :destroy

  validates :addon_key, presence: true
  validates :name, presence: true

  scope :for_addon, ->(key) { where(addon_key: key) }
end
