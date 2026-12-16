# What a visitor is handed out of the folder: the listed rows minus backups and anything under a
# depth-one folder the maker left off the public page (Project#hidden_folder_ids, set in the
# Publishing tab). Hidden is not unpermitted: `#permits?` still answers a hidden file's own link;
# this decides only what the page advertises.
module Project::Publication::HiddenFolders
  extend ActiveSupport::Concern

  # Every listed row except backups and whatever sits under a folder the maker hid. A hidden folder
  # leaves the visitor's page and the bundle.
  #
  # The bundle and the BOM CSV start from this list, so a new reader of it is right because of what
  # it reads. The page's Files section (`#files`) asks the listing its own newest-first question
  # and leaves the same folders out by the same column (`hidden:`), at depth one, where both rules
  # draw the line. Readers that resolve nodes elsewhere ask the same question through `hidden?`, or
  # `#shown?` where the node must also be permitted. Authored content (a README's links, a BOM
  # line's file) names a file on purpose and reads `listing` and `permits?` instead.
  #
  # Hidden is decided by ancestry, never by the capped listing: a picture in a hidden folder past
  # FILE_CAP must still count as hidden when the hero resolves it directly.
  # Backups are out because a visitor's page renders none.
  def shown_rows = @shown_rows ||= listing.all_rows.reject { |row| row.backup? || hidden?(row.node) }

  # The same answer for one node resolved outside the listing (the hero): permitted
  # and not hidden. A hidden file stays permitted; this page only stops showing it.
  def shown?(node) = permits?(node) && !hidden?(node)

  class_methods do
    # The depth-one folder a dir sits under, or the dir itself when it is one; nil at the folder's
    # root, outside the folder, or when the walk breaks before reaching it. Depth one is what the
    # Publishing tab lists, so this is the folder whose id in Project#hidden_folder_ids hides
    # everything beneath it.
    #
    # It walks up from the dir and stops at the project folder, so nothing above the folder takes
    # part. Not `ancestors_of`, which answers nil for the whole chain when any ancestor is missing:
    # a tombstoned `Projects/` would then read every hidden folder as shown. A break below the folder
    # (a missing dir, or a cycle stopped by `seen`) reads as not hidden; such a file is neither
    # listed nor permitted by ancestry anyway.
    #
    # A class method, like `claimed?`, so a caller with no listing can ask it.
    def depth_one_dir(dir_id, tree:, folder_node_id:)
      return nil unless folder_node_id

      seen = Set.new
      below = nil
      current = dir_id
      while current && seen.add?(current)
        return below if current == folder_node_id

        below = current
        current = tree.parent_of(current)
      end
      nil
    end
  end

  private

  # Is this file under a folder the maker hid? A file asks about the dir it sits in.
  def hidden?(node) = hidden_dir?(node.parent_node_id)

  # Is this directory under (or itself) a depth-one folder the maker left off the public page?
  # Asked of the project's own column, never the layout: hiding a panel arranges a page and
  # publishes nothing. Memoised per dir. `listing.folder_id`, not the raw column: it is nil unless
  # the tree knows the folder, the same gate `claimed?` applies.
  def hidden_dir?(dir_id)
    @hidden_dirs ||= {}
    return @hidden_dirs[dir_id] if @hidden_dirs.key?(dir_id)

    depth_one = self.class.depth_one_dir(dir_id, tree:, folder_node_id: listing.folder_id)
    @hidden_dirs[dir_id] = !depth_one.nil? && project.folder_hidden?(depth_one)
  end
end
