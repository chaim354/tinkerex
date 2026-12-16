# The Files section of a project page: the files at the top of the folder ("Loose"), then one row
# per subfolder, each holding its newest files from anywhere beneath it. The one definition for the
# maker's page and a visitor's, so the two cannot disagree about which files a row holds or what
# order the rows come in. Every file is in exactly one row; backups are in none, because a page
# draws them in a row of their own or not at all.
#
# `hidden:` are folder node ids left out, a visitor's page's hidden folders. The top of the folder
# is never left out: nothing offers to hide it.
#
# One query for every row (Project::FolderListing#newest_by_group), asked on first read.
class Project::FilesSection
  PEEK = 5 # the tiles a row shows before it is opened

  # One row. `rows` are Project::FolderListing::Row, newest first, at most the row's share of the
  # tile cap; `total` is every file the folder holds, backups excepted. `dir_ids` is the folder and
  # every dir beneath it.
  Folder = Data.define(:node_id, :name, :path, :repo, :loose, :dir_ids, :total, :rows) do
    def repo? = repo
    def loose? = loose
    def empty? = total.zero?
    # The cap left some of this folder's files out.
    def cut? = rows.size < total
    def newest_at = rows.first&.node&.updated_at
    # The rows drawn before the row is opened, and the ones behind "Show all".
    def peek = rows.first(PEEK)
    def rest = rows.drop(PEEK)
  end

  def initialize(listing, hidden: [])
    @listing = listing
    @hidden = hidden.map(&:to_s).to_set
  end

  # The files at the top of the folder, or nil when it holds none.
  def loose = groups.find { |folder| folder.loose? && !folder.empty? }

  # The subfolders: the one whose newest file changed most recently first, then the empty ones by
  # name.
  def folders
    @folders ||= groups.reject(&:loose?).sort_by do |folder|
      [ folder.empty? ? 1 : 0, -(folder.newest_at&.to_f || 0), folder.name.to_s.downcase, folder.node_id ]
    end
  end

  # Every row with something in it, in page order.
  def filled = [ loose, *folders.reject(&:empty?) ].compact

  # Every file the section holds, drawn or not.
  def total = groups.sum(&:total)

  # Every Row the section draws. Each row's first PEEK come first: the thumbnail backfill budget is
  # spent in order (Previews::ThumbnailMap), and those are the tiles on screen.
  def rows
    @rows ||= filled.flat_map(&:peek) + filled.flat_map(&:rest)
  end

  private

  def groups
    @groups ||= begin
      all = @listing.file_groups
      kept = all.reject { |group| group.node_id != @listing.folder_id && @hidden.include?(group.node_id) }
      newest = @listing.newest_by_group(skip: all.map(&:node_id) - kept.map(&:node_id))
      kept.map do |group|
        found = newest[group.node_id]
        Folder.new(node_id: group.node_id, name: group.name, path: group.path, repo: group.repo,
                   loose: group.node_id == @listing.folder_id, dir_ids: group.dir_ids,
                   total: found ? found.total : 0,
                   rows: found ? found.nodes.map { |node| row(node) } : [])
      end
    end
  end

  def row(node)
    Project::FolderListing::Row.new(node:, attachment: nil, linked: false, section: @listing.section_for(node))
  end
end
