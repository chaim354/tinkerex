# WHAT THE PAGE SHOWS OUT OF THE FOLDER: the listed rows minus backups and anything under a
# depth-one folder the maker hid. Hidden is not unpermitted — `#permits?`
# (Project::Publication::Permission) still answers a hidden file's own link; this decides only
# what the page advertises. Moved out of app/models/project/publication.rb verbatim.
module Project::Publication::HiddenFolders
  extend ActiveSupport::Concern

  # WHAT THIS PAGE SHOWS OUT OF THE FOLDER: every listed row except the backups and whatever sits
  # under a folder the maker hid (2026-10-19, F-S14-1; spec decisions 2 and 10). A hidden folder
  # leaves the visitor's page AND the bundle — the page because `visible_panels` never yields its
  # key, everything else because it reads this list.
  #
  # ONE LIST, AND EVERY DERIVED READER STARTS FROM IT. A derived reader is anything a visitor gets
  # because the app walked the folder. `bundle_files`, `bundle_path_for`, `kicad_rows` and `thumbs`
  # read this list. `photo_rows`, `repo_cards`, `cover_node` and `block_image_node` resolve their
  # nodes elsewhere and ask the same ancestry question: `hidden?`, or `#shown?` where the node must
  # also be permitted. Before this there were seven inline filters over two Sets, and the first two
  # readers that forgot theirs (the repo cards and the KiCad rows) were found by review, not by the
  # rule. A new derived reader is now right because of what it reads.
  # AUTHORED prose does not start here. A README's own links and images, a text block and a BOM
  # line's file link are things the maker wrote that name a file, so they read `listing` and
  # `permits?` (decision 2: hidden is not unpermitted).
  #
  # HIDDEN IS DECIDED BY ANCESTRY, walking up from a file to the project folder and no further
  # (`.depth_one_dir`), NEVER BY THE CAPPED LISTING. `permits?` refuses the capped listing as its
  # basis for the same reason. The Sets this replaced were built from the listing, which stops at
  # FILE_CAP. A picture in a hidden folder whose name sorted past its folder's share of the cap
  # was in neither Set, so the hero (`find_by`) and an image block (`page_nodes`),
  # which resolve nodes outside the listing, showed it as the page's largest image
  # (public_project_test.rb drives it). Backups are out because a visitor's page renders none: a
  # rescue copy is noise to everyone but the maker.
  def shown_rows = @shown_rows ||= listing.all_rows.reject { |row| row.backup? || hidden?(row.node) }

  # The same answer for ONE node resolved outside the listing (the hero, an image block): permitted,
  # and not under a folder the maker hid. A hidden file stays PERMITTED. It still answers its own
  # link, and this page only stops showing it.
  def shown?(node) = permits?(node) && !hidden?(node)

  class_methods do
    # THE DEPTH-ONE FOLDER A DIR SITS UNDER, or the dir itself when it is one. nil at the folder's
    # own root, outside the folder, or when the walk breaks before it reaches the folder. Depth one is
    # where a panel is (spec decision 3), so this is the folder whose `folder:` key hides everything
    # beneath it (`#hidden_dir?`).
    #
    # IT WALKS UP FROM THE DIR AND STOPS AT THE PROJECT FOLDER, so nothing ABOVE the folder takes part
    # (review of #430). `ancestors_of` is the wrong walk here: it answers nil for the whole chain when
    # any ancestor is missing. A tombstoned `Projects/` above a live project folder therefore read
    # every hidden folder as shown, while the listing, which walks DOWN from the folder, still held
    # their files for the bundle, the Photos and Schematics panels and the repo cards
    # (public_project_test.rb). A break BELOW the folder still reads as not hidden: a missing dir, or a
    # cycle, which the `seen` set stops. A file there is neither listed nor permitted by ancestry, so
    # only an attachment can show it, and `permits?` still gates that.
    #
    # It is a class method, like `claimed?`, so that a caller with no listing in hand can ask it too.
    # `permitted_cover_ids` would be that caller, and does not ask it yet (see the note there).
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

  # IS THIS DIRECTORY UNDER (OR ITSELF) A DEPTH-ONE FOLDER WHOSE PANEL THE MAKER HID? Asked of the
  # saved layout, the one `visible_panels` renders from. The layout's vocabulary is this page's own
  # depth-one folders, so no other key can be hidden. Memoised per dir, because the rows of one
  # folder share the answer. `listing.folder_id` and not the raw column: it is nil unless the tree
  # knows the folder, which is the gate `claimed?` applies.
  def hidden_dir?(dir_id)
    @hidden_dirs ||= {}
    return @hidden_dirs[dir_id] if @hidden_dirs.key?(dir_id)

    depth_one = self.class.depth_one_dir(dir_id, tree:, folder_node_id: listing.folder_id)
    @hidden_dirs[dir_id] = !depth_one.nil? && layout.hidden?(Project::Kind.folder_key(depth_one))
  end
end
