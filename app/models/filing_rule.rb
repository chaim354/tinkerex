# One user's answer to "which subfolder of `Projects/<slug>/` does this extension file into".
# Seeded per `FileAttachment::ROLE_BY_EXT` extension on a user's first read
# (`FilingRule::Lookup.seed!`); after that these rows are the truth `Project::Folders.folder_for`
# reads, edited on the Shelves page. `folder` names a Shelf by string. An extension with no rule
# files into "other" (see `Project::Folders`).
class FilingRule < ApplicationRecord
  belongs_to :user

  # ".STL" typed into the form and "stl" from the seed must land on the same row.
  # `delete_prefix(".")`, not `delete(".")`: a leading dot is the only one a human would type here.
  normalizes :ext, with: ->(e) { e.to_s.strip.downcase.delete_prefix(".") }
  normalizes :folder, with: ->(f) { f.to_s.strip.downcase }

  # Wider than `FilesController::EXT_RE` on purpose. A key here is an extension as
  # `Project::Folders.ext_of` reads it, and `.kicad_sch`/`.kicad_pcb` are nine characters with an
  # underscore. EXT_RE is the Files page's bound (an extension it rejects renders a chip that does
  # nothing), which `FileAttachment::ROLE_BY_EXT` must meet (docs/invariants/files-preview.md).
  #
  # A filing rule renders no chip and grants no role; it answers only which subfolder, so it can
  # carry a key the vocabulary cannot. A `.kicad_sch` file's role stays `other` and its folder is
  # `pcb`.
  #
  # 12 leaves headroom without letting a pasted filename become a key. No dot (`ext_of` never
  # produces one), no dash, no space.
  KEY_RE = /\A[a-z0-9_]{1,12}\z/

  validates :ext, presence: true, format: { with: KEY_RE }
  validates :ext, uniqueness: { scope: :user_id }
  validates :folder, presence: true
  validate :folder_is_a_plain_segment

  # One path segment the library will accept as a folder name. Shared with Shelf, whose name is
  # the folder these rules file into, so the two cannot disagree.
  def self.plain_segment?(name)
    Node::Move.valid_leaf_name?(name) && !name.include?("/") &&
      !Library::ReservedNames.reserved?(name)
  end

  # Seed a user's rules from the default map, once (FilingRule::Lookup.seed! says when it does not).
  def self.seed!(user) = Lookup.seed!(user)

  private

  # The two questions every leaf-name door asks (CLAUDE.md §14b), plus a slash refusal: a folder
  # here is one path segment, because #place resolves it as a single child of the project's folder.
  def folder_is_a_plain_segment
    return if folder.blank? # presence: true already reports this

    ok = self.class.plain_segment?(folder)
    errors.add(:folder, "isn't allowed - #{folder.inspect} can't be a folder name") unless ok
  end
end
