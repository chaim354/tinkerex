# A content block on a project's page. All kinds share one table because they are arranged as one
# thing (a block sits in the page's order beside the panels under `block:<key>`), and the kind
# decides which columns mean anything. Fields are checked against the kind here, the second lock
# behind Project::LayoutDocument's, so no door can store a link without a URL.
#
# `key` is the layout's handle, not `id`: it appears in the YAML as `id:` so a pasted layout can
# name a block, and a row id would leak ordinal facts about the database into shareable text.
#
# Markdown in `body` is rendered on every read through Markdown, which sanitises; nothing
# here is trusted as HTML.
class ProjectBlock < ApplicationRecord
  # `file`: any file from the project folder, shown inline through its
  # own viewer — the file page's preview area in a frame, or an HTML file running in the sandbox
  # (projects/_block_panel). An `image` block stays its own kind: a figure with a caption, not a viewer.
  KINDS = %w[text link image file].freeze
  # What the editor calls each kind of block.
  LABELS = { "text" => "Text block", "link" => "Link", "image" => "Image", "file" => "File" }.freeze
  HEADING_MAX = 80
  LINE_MAX = 200
  BODY_MAX = 20 * 1024
  CAP = 40
  KEY_FORMAT = /\A[0-9a-f]{12}\z/
  # Case-insensitive: RFC 3986 makes the scheme so, and a pasted `HTTPS://…` looks right to a
  # maker. `JAVASCRIPT:` still fails either way.
  URL_FORMAT = %r{\Ahttps?://[^\s/]+\S*\z}i
  URL_MAX = 2048

  belongs_to :user
  belongs_to :project

  normalizes :heading, :url, :line, :caption, with: ->(s) { s.to_s.gsub(/\s+/, " ").strip.presence }

  before_validation { self.key = self.class.new_key if key.blank? }

  enum :kind, KINDS.index_with(&:itself), validate: true
  validates :key, presence: true, format: { with: KEY_FORMAT }, uniqueness: { scope: :project_id }
  validates :heading, length: { maximum: HEADING_MAX }
  # Unconditional, like every other bound on this row: `url` is storable on any kind through a
  # hand-posted draft.
  validates :url, length: { maximum: URL_MAX }
  validates :line, :caption, length: { maximum: LINE_MAX }
  validates :body, length: { maximum: BODY_MAX }
  validate :fields_match_kind
  validate :project_belongs_to_user

  def self.new_key = SecureRandom.hex(6)

  def layout_key = Project::Kind.block_key(key)

  # What the editor calls this block. A block has no PANEL_LABELS entry and no folder name to fall
  # back on, and the heading is what tells two text blocks apart in an aria label.
  def label
    name = LABELS.fetch(kind, "Block")
    heading.present? ? "#{name}: #{heading}" : name
  end

  private

  def fields_match_kind
    case kind
    when "text"
      errors.add(:body, "or a heading is required for a text block") if body.blank? && heading.blank?
    when "link"
      errors.add(:url, "must be an http or https URL") unless valid_link_url?
      errors.add(:heading, "is required for a link") if heading.blank?
    when "image"
      errors.add(:node_id, "is required for an image") if node_id.blank?
    when "file"
      errors.add(:node_id, "is required for a file block") if node_id.blank?
    end
  end

  # The rescue sits around the parse, not the method: a method-level rescue would skip the
  # heading check, reporting one error of two.
  def valid_link_url?
    url.to_s.match?(URL_FORMAT) && URI.parse(url).host.present?
  rescue URI::InvalidURIError
    false
  end

  def project_belongs_to_user
    unless Project.exists?(id: project_id, user_id: user_id)
      errors.add(:project_id, "must reference your own project")
    end
  end
end
