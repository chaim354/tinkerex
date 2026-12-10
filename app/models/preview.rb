# Catalog-side preview record: one per (user, node_id, kind), repointed as the file's content and
# renderer move (§14b). References a file only by its stable node_id. The rendered asset is an
# ActiveStorage attachment served via the blob URL, keeping bytes off Rails (§15).
class Preview < ApplicationRecord
  belongs_to :user
  has_one_attached :asset

  # `geometry` is a JSON payload, not an image: the coordinates behind the Measure view.
  KINDS = %w[thumbnail model_glb render geometry].freeze
  # The kinds whose artifact is data measured from: an older build is wrong, not merely old
  # (§14h). Every other kind is a picture of the file.
  MEASURED_KINDS = %w[geometry].freeze
  # pending -> processing -> ready | failed | unsupported, and ready -> rebuilding -> ready when
  # only the renderer moved. `unsupported` is a deliberate non-error terminal state (no permissive
  # renderer for the type), distinct from `failed`.
  #
  # `rebuilding` is a ready row whose next build is queued: its asset is a correct picture of this
  # content and stays on screen, but nothing that measures from it may read it as ready.
  STATUSES = %w[pending processing rebuilding ready failed unsupported].freeze
  # The statuses that claim a job is coming. Only `Previews::Enqueue::STALLED_AFTER` verifies the
  # claim, so a status added here must be healed by that window. `rebuilding` is in it: a lost
  # rebuild job would otherwise show an older build for good.
  IN_FLIGHT = %w[pending processing rebuilding].freeze
  # Who made the picture. `renderer` is the server-side render; `viewer` is a PNG the maker took in
  # the 3D viewer. A viewer row whose content token still matches is current whatever the renderer
  # revision, and GeneratePreviewJob never writes over one; a content change hands it back to the
  # renderer.
  SOURCES = %w[renderer viewer].freeze

  validates :node_id, presence: true
  enum :kind, KINDS.index_with(&:itself), validate: true
  # Not an enum: a generated `ready?` or `Preview.ready` is the bare comparison the predicates below
  # keep out of consumers, in a spelling test/architecture_invariants_test.rb's sweep cannot see.
  validates :status,  inclusion: { in: STATUSES }
  enum :source, SOURCES.index_with(&:itself), validate: true
  # One row per (user, node, kind). `version_id` is a mutable column recording which content the
  # asset was rendered from, repointed by Enqueue; keying on it would mint a row on every save.
  validates :node_id, uniqueness: { scope: %i[user_id kind] }

  scope :of_kind,     ->(k) { where(kind: k) if k.present? }
  scope :for_node,    ->(n) { where(node_id: n) if n.present? }
  scope :for_version, ->(v) { where(version_id: v) if v.present? }

  # Status classes, named once. Consumers ask these instead of comparing `status` to a literal:
  # `rebuilding` makes a bare `== "ready"` wrong in a different way at every site, and
  # test/architecture_invariants_test.rb refuses that literal outside this file. Each reads
  # `status` before `asset`, so a row with nothing to show costs no attachment query.

  # A job is believed to be coming for this row, until `Enqueue.stalled?` stops believing it.
  def in_flight? = IN_FLIGHT.include?(status)

  # There is a picture of this content to show: the current build, or an older build's asset
  # while its rebuild is queued. Surfaces that show an artifact ask this.
  def showable? = (status == "ready" || status == "rebuilding") && asset.attached?

  # The attached asset is the build these coordinates name. Surfaces that measure ask this: an
  # older build's Measure payload is wrong, not merely old (§14h).
  def current_build? = status == "ready" && asset.attached?

  # A real render or fetch error — the one terminal state an eager seam retries.
  def failed? = status == "failed"

  # This row's artifact is data a surface measures from (`MEASURED_KINDS`), not a picture.
  def measured? = MEASURED_KINDS.include?(kind)

  # What a door that hands this row's asset out may call ready: a picture while `showable?`,
  # measured data only as the `current_build?`. Every such door asks this one predicate, so they
  # cannot disagree about a row.
  def servable? = measured? ? current_build? : showable?

  # The status told to wires that predate `rebuilding` (/files/thumbnails and the v1 API, whose
  # client documents "url is null until status == ready"). A rebuild that is not servable reads
  # `pending`, as the web Measure poll says for the same row. A ready row whose asset is gone still
  # reads `ready`, with no url: deliberate wire behaviour.
  def wire_status
    return "ready" if servable?

    status == "rebuilding" ? "pending" : status
  end
end
