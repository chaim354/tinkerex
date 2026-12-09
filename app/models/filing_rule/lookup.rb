# The extension map, per user: which subfolder of Projects/<slug>/ the intake sweep files each
# extension into. Seeded once, on the first read, from the role default
# (Project::Folders::ROLE_FOLDERS over FileAttachment::ROLE_BY_EXT) plus `BEYOND_ROLE_BY_EXT`;
# from then on the user's rows are the truth. The seed is never a fallback that would silently
# overrule an edit.
class FilingRule::Lookup
  def self.for(user) = new(user).to_h

  # Keys the vocabulary cannot carry: `kicad_sch`/`kicad_pcb` fail `FilesController::EXT_RE`, so
  # they can never be ROLE_BY_EXT entries, but `FilingRule::KEY_RE` admits them. A migration seeds
  # them for existing users.
  #
  # `pcb`, not `cad`: a schematic and a board layout belong with the board's fabrication outputs.
  # A literal folder name because there is no role to look one up by, so filing_rules_test.rb
  # asserts they pass FilingRule's validation.
  #
  # Keep this small: every entry claims a real format whose extension the Files page cannot filter.
  BEYOND_ROLE_BY_EXT = { "kicad_sch" => "pcb", "kicad_pcb" => "pcb" }.freeze

  # Idempotent, and "never seeded" means no rules and no shelves. Rules alone cannot tell "never
  # seeded" from "every row removed", which the Shelves page reaches (removing a shelf takes its
  # rules); reseeding then would bring back every shelf the maker just removed. A user who has
  # opened the Shelves page holds at least `other`, which cannot be removed, so a shelf row is
  # the stamp.
  #
  # `exists?` on rules keeps a user holding only some rows at exactly those rows, rather than
  # having every missing extension topped up from the seed (`insert_all` skips existing rows, so
  # without the guard it would add only the missing ones).
  def self.seed!(user)
    return if user.filing_rules.exists? || user.shelves.exists?

    now = Time.current
    rows = FileAttachment::ROLE_BY_EXT.map do |ext, role|
      { user_id: user.id, ext:, folder: Project::Folders::ROLE_FOLDERS.fetch(role),
        created_at: now, updated_at: now }
    end
    rows += BEYOND_ROLE_BY_EXT.map do |ext, folder|
      { user_id: user.id, ext:, folder:, created_at: now, updated_at: now }
    end
    FilingRule.insert_all(rows) if rows.any?
  end

  def initialize(user)
    self.class.seed!(user)
    @map = user.filing_rules.pluck(:ext, :folder).to_h # one query after the seed
  end

  def to_h = @map
end
