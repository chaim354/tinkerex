# A 3D-print model in the catalog: a cover, metadata, its files (via the polymorphic
# FileAttachment), tags, and a print log. Distinct from Project (a build). Its files
# live at Models/<slug>/ in the ordinary file library — this record is a curated view over
# them, so nothing here touches sync/changelog/mounts (§10).
#
# The web app's catalog, narrower than Item (the desktop client's): a Model is a 3D-print model,
# swept in by Model::Intake, shelf-scoped and dismissible. Both survive on purpose
# (docs/invariants/model-intake.md).
class Model < ApplicationRecord
  PRINT_STATUSES = %w[want_to_print printed failed].freeze

  # One label per status, read by the filter chip, the badge and the edit form alike, so one state
  # never shows two words on one screen. A label must come from here, never a CSS text-transform.
  # "Want to print", not "Wanted": "Wanted" on a model nobody chose reads as a claim.
  PRINT_STATUS_LABELS = {
    "want_to_print" => "Want to print", "printed" => "Printed", "failed" => "Failed"
  }.freeze

  # Falls back to the humanised status rather than raising: a readable word beats a 500.
  # cohesion_vocabulary_test.rb pins that every status has a label.
  def self.print_status_label(status) =
    PRINT_STATUS_LABELS.fetch(status.to_s) { status.to_s.tr("_", " ").upcase_first }

  def print_status_label = self.class.print_status_label(print_status)

  # The column's default wears no badge: every swept model starts at it, so it says nothing. Read
  # from the schema, so the two cannot disagree.
  def default_print_status? = print_status == self.class.column_defaults["print_status"]

  # Which door wrote the row: "import" is models#new; "auto" is Model::Intake's sweep. They differ
  # in one user-visible way (ModelsController#destroy). Not named after the `origin` column,
  # because Item's origin answers a different question (Item::ACQUISITION_ORIGINS).
  ROW_ORIGINS = %w[import auto].freeze

  belongs_to :user

  has_many :file_attachments, -> { order(:position) },
           as: :attachable, dependent: :destroy
  include Taggable
  has_many :print_runs, -> { order(:printed_on, :id) }, dependent: :destroy

  before_validation :ensure_slug

  validates :title, presence: true
  validates :slug, presence: true, uniqueness: { scope: :user_id }
  validates :print_status, inclusion: { in: PRINT_STATUSES }
  validates :origin, inclusion: { in: ROW_ORIGINS }

  scope :by_status, ->(s) { where(print_status: s) if s.present? }

  # What the 3D models view and a folder's model strip show. A dismissed auto model is the user's
  # permanent "I do not want this"; the row survives only so the next sweep does not recreate it.
  scope :catalogued, -> { where(dismissed_at: nil) }

  def auto? = origin == "auto"

  # A sweep-made model whose files are all gone. The catalog hides it rather than dismissing or
  # destroying it (the row returns the moment a file does; docs/invariants/model-intake.md), and
  # every place that lists models hides it through this one predicate. The Add-model picker's SQL
  # copy is the one exception, because it must filter before its LIMIT. Reads the loaded
  # :file_attachments when the caller included them.
  def hollow? = auto? && file_attachments.empty?

  def to_param = slug

  # The node representing this model: explicit override, else first image, else first model file
  # (its rendered 3D thumbnail via Previews), else the first attachment by position, else
  # nil. Reads loaded file_attachments; callers rendering many cards should include(:file_attachments).
  def cover_node_id
    self[:cover_node_id].presence || derived_cover_node_id
  end

  # Which folder each model sits in: `{ model.id => dir node_id }`. A nil value is the library
  # root; a model that cannot be placed has no entry. The one definition: project groups, cards,
  # the Add-model picker, search and a tag's page all read it, so they cannot disagree.
  #
  # A model's key is `auto_node_id` for a sweep-made model (a folder, or the file of a one-file
  # model), else an import's `folder_node_id`, else its first file. A key that is a live folder is
  # the place; any other key is placed in the folder that holds it, read from `nodes` unscoped, so
  # a key in the trash keeps its folder until FileAttachment::Reaper clears the model's rows.
  #
  # Constant in queries whatever the caller loaded. `tree` is the caller's Library::Tree.
  def self.placements(user, models, tree:)
    keyless = models.select { |m| m.auto_node_id.nil? && m.folder_node_id.nil? }
    ActiveRecord::Associations::Preloader.new(records: keyless, associations: :file_attachments).call

    keys = models.to_h { |m| [ m.id, m.auto_node_id || m.folder_node_id || m.file_attachments.first&.node_id ] }.compact
    held = keys.values.uniq.reject { |id| tree.dir?(id) }
    holders = held.empty? ? {} : user.nodes.where(node_id: held).pluck(:node_id, :parent_node_id).to_h
    keys.each_with_object({}) do |(id, key), places|
      if tree.dir?(key) then places[id] = key
      elsif holders.key?(key) then places[id] = holders[key]
      end
    end
  end

  # What tells one card from another on the 3D models view: the formats of the model's meshes and
  # the folder it sits in. The sweep makes one model per file on a shelf, so `tetra.stl` and
  # `tetra.obj` are two models titled "tetra". `folder` is the path of the model's place: "" is the
  # library root, nil means no place or an unresolvable chain, which the card leaves out.
  #
  # Constant in queries; a caller that already built `tree` and `places` hands them in. Reads the
  # loaded :file_attachments, as `hollow?` and the cover do.
  CardFacts = Data.define(:extensions, :folder)

  def self.card_facts(user, models, tree: nil, places: nil)
    return {} if models.empty?

    meshes = models.to_h { |m| [ m.id, m.file_attachments.select { |a| a.role == "model" }.map(&:node_id) ] }
    ids = meshes.values.flatten.uniq
    names = ids.empty? ? {} : user.nodes.present.where(node_id: ids).pluck(:node_id, :name).to_h
    tree ||= Library::Tree.new(user)
    places ||= placements(user, models, tree:)
    models.to_h do |m|
      extensions = meshes[m.id].filter_map { |id| names[id] }
                               .map { |name| File.extname(name).delete(".").upcase }.reject(&:empty?).uniq.sort
      folder = tree.path_for(places[m.id]) if places.key?(m.id)
      [ m.id, CardFacts.new(extensions:, folder:) ]
    end
  end

  # The catalogued model whose strip the Library shows in this folder, or nil (Model::Folder).
  def self.shown_in_folder(user, folder_node_id) = Folder.model_in(user, folder_node_id)

  # The 3D models view's project groups, as [Model::Projects::Group] (Model::Projects).
  def self.group_by_project(user, models, tree: nil, places: nil, order: :name) =
    Projects.group(user, models, tree:, places:, order:)

  # This model's "In projects" row for `user`: located, linked, available (Model::ProjectChoices).
  def project_choices_for(user) = ProjectChoices.for(user, self)

  # Return the model's library folder node, (re)creating `Models/<slug>` if folder_node_id is
  # nil or points at a tombstoned/missing node (the user deleted it in the Files browser). Called
  # best-effort at create time (the controller rescues) and authoritatively at upload time, so it
  # must be idempotent — Library::Folder.ensure_path! is.
  def ensure_library_folder!(acting_user)
    if folder_node_id.present?
      live = acting_user.nodes.present.find_by(node_id: folder_node_id, kind: "dir")
      return live if live
    end
    folder = Library::Folder.ensure_path!(acting_user, [ "Models", slug ])
    update_column(:folder_node_id, folder.node_id)
    folder
  end

  private

  # Friendly URLs + collision-proof: two "Benchy" imports must both succeed, so a taken slug
  # gets -2, -3, ... (Project fails validation on collision; import can't afford that).
  def ensure_slug
    base = (slug.presence || title).to_s.strip.downcase
             .gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")
    base = "model" if base.blank?
    candidate = base
    n = 2
    while user && user.models.where.not(id: id).exists?(slug: candidate)
      candidate = "#{base}-#{n}"
      n += 1
    end
    self.slug = candidate
  end

  def derived_cover_node_id
    atts = file_attachments.sort_by { |a| [ a.position, a.id ] }
    pick = atts.find { |a| a.role == "image" } ||
           atts.find { |a| a.role == "model" } ||
           atts.first
    pick&.node_id
  end
end
