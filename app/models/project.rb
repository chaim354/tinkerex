class Project < ApplicationRecord
  belongs_to :user

  STATUSES = %w[planning active paused done archived].freeze

  # `autofile`: may Project::Intake move files inside this project's folder? Off, the sweep still
  # attaches what it finds (Project::Intake#call says why the two halves split).
  #
  # `last_swept_at` / `last_sweep_moves` record the last sweep, written only by
  # Project::Intake#record_sweep!. `last_sweep_moves` stays nil until a sweep allowed to file has
  # finished once: nil and 0 are different facts.

  # `discovered_at` is stamped only by Project::Discovery, `opened_at` only by
  # ProjectsController#show. An adopted project keeps `discovered_at` nil on purpose: the maker
  # made it, so it is never "new to you".

  # private is the default and the only state with no public URL; unlisted needs the token;
  # public is listed on /u/:handle and /explore.
  VISIBILITIES = %w[private unlisted public].freeze
  # SPDX ids → labels. Hardware-first: the three CERN OHL v2 flavours, then the usual suspects.
  LICENSES = {
    "CERN-OHL-P-2.0" => "CERN OHL v2 Permissive",
    "CERN-OHL-W-2.0" => "CERN OHL v2 Weakly Reciprocal",
    "CERN-OHL-S-2.0" => "CERN OHL v2 Strongly Reciprocal",
    "TAPR-OHL-1.0"   => "TAPR Open Hardware License",
    "CC-BY-4.0"      => "Creative Commons Attribution 4.0",
    "CC-BY-SA-4.0"   => "Creative Commons Attribution-ShareAlike 4.0",
    "CC0-1.0"        => "CC0 1.0 (public domain)",
    "MIT"            => "MIT",
    "Apache-2.0"     => "Apache 2.0",
    "GPL-3.0-or-later" => "GNU GPL v3 or later"
  }.freeze

  # The project's type. Suggested from the folder's contents when the app creates the project,
  # editable afterwards, and never re-derived: re-suggesting would silently rearrange a page the
  # maker may have arranged themselves.
  KINDS = %w[laser print cnc electronics mixed other].freeze

  # The project page's panels. This order is `other`'s preset, and `other` is the column default,
  # so a migration alone changes no page.
  #
  # Add a panel here or it renders for nobody: projects/show.html.erb renders `projects/_<key>`
  # for each visible key, so the key must equal the partial's basename. Nothing outside this
  # constant may reach that loop: Project::Kind.layout_for and Projects::PanelsController both
  # intersect with it, so `render` is never handed a partial that does not exist.
  #
  # `publish` is not a panel (its settings live on the Publishing tab); a stored order naming it
  # reads without it, and a pasted YAML naming it is skipped (LayoutDocument::RETIRED_PANELS).
  PANELS = %w[readme attachments photos models schematics build_log tasks bom wiring releases sheets calculations].freeze

  # How one panel draws what it holds, chosen per panel and stored in `panels["views"]`.
  # `browser` (Miller columns) needs a session, so a visitor's page reads it as `list`.
  # This is the whole vocabulary; layout_for drops any other value.
  VIEWS = %w[tiles list browser].freeze

  # The chooser's label for each panel. Its own map rather than `key.humanize`, because the labels
  # must match the panels' headings and several do not humanize (`attachments` is "Files").
  # Totality pinned in project_kind_test.rb.
  PANEL_LABELS = {
    "readme" => "README",
    "attachments" => "Files", "photos" => "Photos", "models" => "3D models", "schematics" => "Schematics",
    "build_log" => "Build log", "tasks" => "Tasks", "bom" => "Bill of materials",
    "wiring" => "Wiring", "releases" => "Releases", "sheets" => "Sheets", "calculations" => "Calculations"
  }.freeze

  has_many :build_log_entries, -> { order(:logged_at) }, dependent: :destroy
  has_many :file_attachments, -> { order(:position) },
           as: :attachable, dependent: :destroy
  include Taggable
  include Project::Filing
  include Project::Page
  has_many :tasks, as: :taskable, dependent: :destroy
  has_many :boms, foreign_key: :project_id, dependent: :destroy
  has_many :sheets, -> { order(:position, :id) }, foreign_key: :project_id, dependent: :destroy
  has_many :connections, -> { order(:position, :id) }, foreign_key: :project_id, dependent: :destroy
  # `:destroy`, not `:nullify`: the row validates `project_belongs_to_user`, so a nulled pointer
  # would be an unsaveable row (§14d). The same holds for releases below.
  has_many :calculations, -> { ordered }, foreign_key: :project_id, dependent: :destroy
  # Row order is creation order; the layout orders blocks on the page.
  has_many :blocks, -> { order(:id) },
           class_name: "ProjectBlock", foreign_key: :project_id, dependent: :destroy
  # Newest first, stated once here for every panel that lists releases.
  has_many :releases, -> { order(published_at: :desc, id: :desc) }, foreign_key: :project_id, dependent: :destroy
  # `:nullify` is the only option that works; do not normalise it to `:destroy`. The ledger
  # outlives the project on purpose: `InventoryItem#quantity_cached` was computed from these rows,
  # and InventoryTransaction's `before_destroy` refuses any delete, so `:destroy` would raise and
  # abort the project's deletion. `:nullify` writes through `update_all`, below the
  # `before_update` guard, and touches only the provenance pointer.
  has_many :inventory_transactions,
           foreign_key: :project_id, dependent: :nullify

  before_validation :ensure_slug
  before_validation :mint_unlisted_token
  # `archived_at` is derived from `status` here and nowhere else: an archived project keeps the
  # moment it was archived (or the one a device handed in), any other status carries none. Do not
  # derive the stamp in a controller or tool.
  before_save { self.archived_at = (archived? ? archived_at || Time.current : nil) }

  normalizes :license, with: ->(l) { l.to_s.strip.presence }

  validates :name, presence: true
  validates :slug, presence: true, uniqueness: { scope: :user_id }
  enum :status, STATUSES.index_with(&:itself), validate: true
  # `scopes: false`: an enum scope is a class method named after its value, and `private` and
  # `public` are Ruby's own on every class, so the declaration raises with scopes on.
  enum :visibility, VISIBILITIES.index_with(&:itself), validate: true, scopes: false
  # Not an enum: `Project.print` would replace Kernel#print, and nothing asks a kind by predicate.
  validates :kind, inclusion: { in: KINDS }
  # No validation on `panels`, on purpose: the read (Project::Kind.layout_for) is total, and a
  # write-time validation could be bypassed by the v1 API, a console or a migration.
  validates :license, inclusion: { in: LICENSES.keys }, allow_nil: true
  validate :publishing_needs_a_handle

  scope :by_status, ->(s) { where(status: s) if s.present? }
  # What User#handle_locked? reads: anything with a public URL to break.
  scope :published,       -> { where.not(visibility: "private") }
  scope :publicly_listed, -> { where(visibility: "public") }

  def published?       = !private?
  def publicly_listed? = public?
  def license_label    = LICENSES[license]

  # URLs use the slug, unique per user. JSON `id` is unchanged.
  def to_param = slug

  # The node_id whose thumbnail represents this project on the list: the user's choice, else the
  # derived pick. A chosen cover whose node was deleted is not checked here, on purpose: this runs
  # once per card, so a liveness query would be an N+1. A dead node just yields no thumbnail, and
  # `FileAttachment::Reaper` clears the column once the undo window closes.
  def cover_node_id
    self[:cover_node_id].presence || derived_cover_node_id
  end

  # The kind's preferred roles first, then the first attachment by position, else nil. Callers
  # rendering many cards should preload with `includes(:file_attachments)`.
  #
  # It reads the relation, never the folder, and adds no query: #cover_node_id runs once per card
  # on the index. A stored `cover_node_id` still wins: a preset is a guess, a chosen cover is an
  # answer, and a guess must never overrule an answer.
  def derived_cover_node_id
    atts = file_attachments.sort_by { |a| [ a.position, a.id ] }
    pick = Project::Kind.hero_roles(kind).filter_map { |role| atts.find { |a| a.role == role } }.first
    (pick || atts.first)&.node_id
  end

  # The latest BOM revision, or nil. The one definition of "latest revision"; every reader calls
  # this rather than repeating the ORDER clause.
  def current_bom
    boms.order(revision: :desc, id: :desc).first
  end

  # The page's layout: this kind's preset with the project's overrides on top. The maker's page,
  # the panel slots and Project::Publication all read this, so the maker's page and a visitor's
  # cannot disagree about what is hidden.
  #
  # Not memoized: a memo on a mutable attribute goes stale for a caller that writes `panels` and
  # reads the layout back in the same request, which Projects::PanelsController does.
  #
  # `folders:` (Project::FolderListing#panel_folders) and `blocks:` (`[[key, kind], …]`) default
  # to `[]`. A caller that renders folder panels or blocks must pass them, or their keys drop out
  # as stale and the panels vanish. `root_repo:` is FolderListing#root_repo?. `stacks:` is never
  # passed by a caller, so no page can draw stacks against a different answer than #stacking?.
  def panel_layout(folders: [], blocks: [], root_repo: false) =
    Project::Kind.layout_for(kind:, overrides: self[:panels], folders:, blocks:, root_repo:,
                                  stacks: stacking?)

  # The project's own choice when it made one, the owner's default otherwise. Not
  # `stack_versions?`: that is ActiveRecord's query method, where nil reads false.
  def stacking? = stack_versions.nil? ? user.stack_versions : stack_versions

  # The panels a caller may render by key, with tab separators filtered out. The two pages read
  # Layout#groups instead.
  def visible_panels(folders: [], blocks: []) = panel_layout(folders:, blocks:).visible.reject { |k| k.start_with?(Project::Kind::TAB_PREFIX) }

  def archive!
    update!(status: "archived")
  end

  # "active" rather than the "planning" default: a project pulled back out of the archive is one
  # you are working on again. The web UI shows archived-or-not, but the v1 API sees the full
  # vocabulary, so this must name a real member of STATUSES.
  def unarchive!
    update!(status: "active")
  end

  # The project's library folder node, or nil. Idempotent.
  #
  # Mints `Projects/<slug>` only when `folder_node_id` is nil. A tombstoned folder is never
  # re-minted: deleting the folder is the maker's own act, its files still wait in the trash under
  # the old node_id, and the folder may live anywhere in the library, so re-minting would put a
  # second folder where the maker never chose.
  #
  # Nil is part of the contract: every caller reads it as "no folder yet".
  def ensure_library_folder!(acting_user)
    return acting_user.nodes.present.find_by(node_id: folder_node_id, kind: "dir") if folder_node_id.present?

    folder = Library::Folder.ensure_path!(acting_user, [ Project::Folders::ROOT, slug ])
    update_column(:folder_node_id, folder.node_id)
    folder
  end

  # The one slug normalization, shared with Project::Discovery.
  def self.slugify(str)
    str.to_s.strip.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")
  end

  # A slug an unattended run cannot fail on: nobody is there to read a validation error. Covers a
  # collision (`Projects/desk-lamp` beside `Projects/Desk Lamp`) and a blank slug (a purely
  # non-Latin name slugifies to "").
  #
  # #ensure_slug is deliberately left alone: a human typing a duplicate name should be told.
  def self.available_slug(user, from:)
    base = slugify(from)
    base = "project" if base.blank?
    candidate = base
    n = 2
    while user.projects.exists?(slug: candidate)
      candidate = "#{base}-#{n}"
      n += 1
    end
    candidate
  end

  private

  # The public URL is /u/<handle>/<slug>, so leaving private without a handle is refused rather
  # than minting a page nobody can reach.
  def publishing_needs_a_handle
    return unless published? && user&.handle.blank?

    errors.add(:visibility, "needs a handle first — choose one under Settings → Account")
  end

  # Minted the first time a project leaves private and never cleared or rotated, so an unlisted
  # link keeps working across unlisted → public → unlisted. `||=`, not `=`: reminting would
  # silently invalidate a link already handed out.
  def mint_unlisted_token
    self.unlisted_token ||= SecureRandom.hex(16) if published?
  end

  def ensure_slug
    source = slug.presence || name
    return if source.blank?
    self.slug = self.class.slugify(source)
  end
end
