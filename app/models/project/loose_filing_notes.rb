# Why a loose file will still be loose after the next scan. For each loose row this answers the one
# refusal a maker can act on, a taken destination ("design/x.svg already exists — rename one to
# file it"), instead of the panel promising a filing that will never happen.
#
# A prediction that reads what the filing pass reads: the user's rules hash fetched once and asked
# per name with Project::Folders.ext_of, never Project::Folders.folder_for per row (a query pair
# each). The occupant is looked for in the listing's own tree, so no further query. It
# deliberately does not predict a `.zip` (whether it files with the board is a content question)
# or a destination past FILE_CAP; both fall back to the ordinary caption, never a wrong sentence.
#
# It never files, moves or creates anything, and never calls the port.
class Project::LooseFilingNotes
  def self.for(user:, listing:, rows:)
    return {} if rows.empty?

    rules = FilingRule::Lookup.for(user)
    dirs = listing.tree.index_by(&:name)
    rows.each_with_object({}) do |row, notes|
      name = row.node.name
      # A README at the root is never filed (Project::Intake's `:project_readme`), so a second one
      # beside the card's says that rather than wearing the "filed on the next scan" caption.
      if Readme::NAMES.include?(name)
        notes[row.node_id] = "A README stays at the project's root."
        next
      end
      next if GerberArchive.archive?(name)

      folder = rules.fetch(Project::Folders.ext_of(name), Project::Folders::OTHER)
      dir = dirs[folder]
      next unless dir && (dir.files.any? { |f| f.node.name == name } || dir.children.any? { |c| c.name == name })

      notes[row.node_id] = "#{folder}/#{name} already exists — rename one to file it."
    end
  end
end
