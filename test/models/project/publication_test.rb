require "test_helper"
require "support/public_fixture"

# STAGE 3, S3-4: the one object every public surface asks. The four questions worth pinning at
# this level are the ones the page cannot show you it got right — section ORDER, what the links
# carry, how the photo list dedupes, and above all the permission matrix, which is cheap to drive
# ten ways here and expensive to drive ten ways through the router.
#
# A FRESH SHARE LIBRARY PER TEST — see test/support/public_fixture.rb's header.
class PublicProjectTest < ActiveSupport::TestCase
  include PublicFixture

  setup do
    @root = use_fresh_share_library!
    @user = make_owner!(handle: "ada")
    @f = seed_public_project!(@user)
    @project = @f[:project]
  end

  def pub = Project::Publication.new(@project.reload)

  # --- shape ------------------------------------------------------------------

  # `sections` IS GONE (folder panels): the visitor's Files panel is the folder ROOT and each
  # subfolder is a panel, so the readers the page uses are `loose_rows` and `folder_sections`.
  test "loose_rows are the folder's own files, and folder_sections name a panel's subfolders relative to it" do
    loose = pub.loose_rows.map { |r| r.node.name }
    # The dot-file is in the folder and NOT in the listing: Project::FolderListing applies
    # Node.visible_entries, the same display rule the owner's own page uses.
    assert_includes loose, "README.md"
    assert_not_includes loose, ".env"

    models = pub.folder_dir(Project::PanelLayout.folder_key(@f[:models].node_id))
    names = pub.folder_sections(models).map(&:first)
    # FOLDER-RELATIVE, not the library path: a visitor never reads "Projects/desk-lamp/…".
    assert_equal 2, names.size, "the panel's own rows, then its nested deep/"
    assert_nil names.first, "a panel's own files carry no sub-heading"
    assert names.compact.none? { |n| n.start_with?("Projects/") }, names.inspect
    assert names.last.to_s.end_with?("deep"), names.inspect
  end

  test "link_params carries the token for an unlisted project and nothing for a public one" do
    assert_equal({}, pub.link_params)

    @project.update!(visibility: "unlisted")
    assert_equal({ k: @project.reload.unlisted_token }, pub.link_params)
    assert_predicate @project.unlisted_token, :present?
  end

  test "file_url_for names the file, forces a download and carries the unlisted token" do
    id = @f[:base].node_id
    assert_equal "/u/ada/desk-lamp/files/#{id}", pub.file_url_for(id)
    assert_equal "/u/ada/desk-lamp/files/#{id}/base.stl", pub.file_url_for(id, filename: "base.stl")
    assert_equal "/u/ada/desk-lamp/files/#{id}?download=1", pub.file_url_for(id, download: true)

    @project.update!(visibility: "unlisted")
    url = pub.file_url_for(id, filename: "base.stl", download: true)
    assert_includes url, "k=#{@project.reload.unlisted_token}"
    assert_includes url, "download=1"
    assert_includes url, "/files/#{id}/base.stl?"
  end

  test "photo_rows merge the folder's images with the entry photos and dedupe by node" do
    ids = pub.photo_rows.map(&:node_id)

    assert_includes ids, @f[:pic].node_id,         "an image in the folder is a photo"
    assert_includes ids, @f[:entry_photo].node_id, "an entry photo outside the folder is a photo"
    assert_equal ids.uniq, ids
    assert_equal pub.photo_rows.map { |r| r.node.name }.sort, pub.photo_rows.map { |r| r.node.name }
  end

  test "a photo attached to an entry AND sitting in the folder appears exactly once" do
    @f[:entry].file_attachments.create!(user: @user, node_id: @f[:pic].node_id, role: "image", position: 1)

    ids = pub.photo_rows.map(&:node_id)
    assert_equal 1, ids.count(@f[:pic].node_id), "the folder row and the attachment are one photo"
  end

  test "kicad_rows find the schematic anywhere in the folder, name-ordered" do
    assert_equal [ "driver.kicad_sch" ], pub.kicad_rows.map { |r| r.node.name }
  end

  test "repo_cards are keyed by the repo dir's node_id and resolve README links publicly" do
    cards = pub.repo_cards

    assert_equal [ @f[:firmware].node_id ], cards.keys
    assert_equal "firmware", cards.values.first.dir.name
  end

  test "bom_lines and connections come from the project, entries newest first" do
    assert_equal 3, pub.bom_lines.size
    assert_equal 2, pub.connections.size
    assert_equal [ @f[:entry].id ], pub.entries.map(&:id)
  end

  # --- the permission matrix --------------------------------------------------
  #
  # The ten cases public_file_test.rb drives through the router, asserted here where each is one
  # line. Both are wanted: this proves the RULE, that one proves the ROUTE applies it.

  test "a file directly in the project folder is permitted" do
    assert pub.permits?(@f[:readme])
  end

  test "a file in a subfolder is permitted" do
    assert pub.permits?(@f[:base])
  end

  test "a file two levels down is permitted by ancestry, not by the listing" do
    assert pub.permits?(@f[:deep_file])
  end

  # `page_nodes` IS EVERY LIVE NODE THE PAGE REFERS TO, PERMITTED OR NOT. `permitted_node` is the
  # same lookup with `permits?` already asked, so a caller cannot hold a node the page may not
  # serve. A dot-named entry photo is the case that tells the two apart: attached, live, refused.
  test "permitted_node answers a page node only when the page may serve it, and the photo list follows" do
    hidden = create_node!(@user, node_id: SecureRandom.uuid, name: ".bench.png", kind: "file",
                          mtime: 1, size: PNG_BYTES.bytesize)
    @f[:entry].file_attachments.create!(user: @user, node_id: hidden.node_id, role: "image", position: 1)
    page = pub

    assert page.page_nodes.key?(hidden.node_id), "the fixture is not a page node at all"
    assert_not page.permits?(hidden)
    assert_nil page.permitted_node(hidden.node_id)
    assert_equal @f[:entry_photo].node_id, page.permitted_node(@f[:entry_photo].node_id).node_id
    assert_not_includes page.photo_rows.map(&:node_id), hidden.node_id
    assert_includes page.photo_rows.map(&:node_id), @f[:entry_photo].node_id
  end

  test "a file attached to a build-log entry is permitted even outside the folder" do
    node = @f[:entry_photo]
    assert_nil node.parent_node_id, "the fixture's entry photo must sit outside the folder"
    assert pub.permits?(node)
  end

  test "a file attached to the project itself is permitted even outside the folder" do
    @project.file_attachments.create!(user: @user, node_id: @f[:outsider].node_id,
                                      role: "model", position: 0)
    assert Project::Publication.new(@project.reload).permits?(@f[:outsider])
  end

  test "an unattached sibling of the folder is refused" do
    assert_not pub.permits?(@f[:outsider])
  end

  test "a directory is refused" do
    assert_not pub.permits?(@f[:models])
  end

  test "a tombstoned file is refused" do
    @f[:base].update!(deleted: true)
    assert_not pub.permits?(@f[:base].reload)
  end

  test "a dot-file inside the folder is refused" do
    assert_not pub.permits?(@f[:dotfile]), ".env is in the folder and must never be a public download"
  end

  # THE VISIBILITY CHECK IS THE OWNER'S. `nodes` is unique on (user_id, node_id), not node_id
  # alone, so an unscoped `Node.visible_entries.where(node_id:)` asks whether ANY user has a
  # visible row with that id -- and another user's plainly named row under the same id would
  # have vouched for this owner's `.env` (S3-4's review). Ids are UUIDs, so this is a guard on
  # the narrowest true statement rather than on a live exploit.
  test "another user's visible row with the same node id does not vouch for a dot-file" do
    other = make_owner!(handle: "bob")
    other.nodes.create!(node_id: @f[:dotfile].node_id, name: "plain.stl", kind: "file", mtime: 1, size: 1)

    assert_not pub.permits?(@f[:dotfile])
  end

  # A PROJECT WITH NO FOLDER STILL OWNS ITS ATTACHMENTS, AND NOTHING ELSE. `folder_node_id` is
  # nullable and publishing needs only a handle, so this state is reachable; the page renders
  # an entry photo living elsewhere by its attachment row, and the route must agree. The
  # ancestry arms stay closed here for the reason the code comment gives: with a nil folder,
  # `Array(ancestors_of(x)).include?(nil)` is true for every chain in the library.
  test "a project with no folder permits its attachments and nothing by ancestry" do
    @project.update_column(:folder_node_id, nil)
    folderless = Project::Publication.new(@project.reload)

    assert folderless.permits?(@f[:entry_photo]), "an attached entry photo is the project's by its row"
    assert_not folderless.permits?(@f[:base]), "a file that was in the folder is unreachable without it"
    assert_not folderless.permits?(@f[:outsider])
  end

  # NOTHING BENEATH A .git MARKER DELIVERS. The listing never descends into one, but permits?
  # walks the Library::Tree, which indexes every live dir; on chunk_remote the catalog mirrors
  # whatever a client synced, so `.git/config` has a plain name, sits under the folder, and
  # would pass the visibility and ancestry checks. Two depths: a file directly inside `.git/`
  # and one nested under it.
  test "a file beneath a .git marker is refused even inside the folder" do
    git = make_dir!(@user, Library::RepoMetadata::DIR_NAME, @f[:models])
    config = make_file!(@user, "config", git)
    hooks = make_dir!(@user, "hooks", git)
    hook = make_file!(@user, "pre-commit", hooks)

    refused = Project::Publication.new(@project.reload)
    assert_not refused.permits?(config)
    assert_not refused.permits?(hook)
    assert refused.permits?(@f[:base]), "a sibling outside the marker is still delivered"
  end

  # The same refusal must not depend on the project having a live folder. An attachment is the
  # project's by its row, wherever the file sits, so with the folder check skipped an attached
  # `.git/config` was a public download.
  test "an attached file beneath a .git marker is refused when the project has no folder" do
    git = make_dir!(@user, Library::RepoMetadata::DIR_NAME, @f[:models])
    config = make_file!(@user, "config", git)
    @project.file_attachments.create!(user: @user, node_id: config.node_id, role: "model", position: 0)
    @project.update_column(:folder_node_id, nil)

    folderless = Project::Publication.new(@project.reload)
    assert_not folderless.permits?(config), "attached, but a repository's internals are never a public download"
    assert folderless.permits?(@f[:entry_photo]), "an ordinary attachment is still delivered"
  end

  # Tombstoning the project folder does two things at once: the project no longer has a live
  # folder, and the chain of directories above the marker is broken, so `ancestors_of` answers nil.
  # The marker sits below the break and must still refuse.
  test "an attached file beneath a .git marker is refused when the chain above the marker is broken" do
    git = make_dir!(@user, Library::RepoMetadata::DIR_NAME, @f[:models])
    hooks = make_dir!(@user, "hooks", git)
    hook = make_file!(@user, "pre-commit", hooks)
    @project.file_attachments.create!(user: @user, node_id: hook.node_id, role: "model", position: 0)
    @user.nodes.find_by!(node_id: @project.folder_node_id).update_column(:deleted, true)

    orphaned = Project::Publication.new(@project.reload)
    assert_nil Library::Tree.new(@user).ancestors_of(hooks.node_id), "the fixture must break the chain"
    assert_not orphaned.permits?(hook), "nested under the marker and attached: still refused"
    assert orphaned.permits?(@f[:entry_photo]), "an ordinary attachment is still delivered"
  end

  # The walk that looks for the marker follows parent pointers itself, so it needs its own guard
  # against a cycle. An attached file inside the cycle is still the project's by its row.
  test "the marker walk stops on a parent cycle instead of hanging" do
    @user.nodes.create!(node_id: "loop-a", name: "alpha", kind: "dir", parent_node_id: "loop-b", mtime: 1, size: 0)
    @user.nodes.create!(node_id: "loop-b", name: "bravo", kind: "dir", parent_node_id: "loop-a", mtime: 1, size: 0)
    inside = @user.nodes.create!(node_id: "loop-file", name: "part.stl", kind: "file", parent_node_id: "loop-a",
                                 mtime: 1, size: 3)
    @project.file_attachments.create!(user: @user, node_id: inside.node_id, role: "model", position: 0)

    looping = Project::Publication.new(@project.reload)
    assert(Timeout.timeout(5) { looping.permits?(inside) })
  end

  test "a cover beneath a .git marker is not a permitted cover when the project has no folder" do
    git = make_dir!(@user, Library::RepoMetadata::DIR_NAME, @f[:models])
    picture = make_file!(@user, "logo.png", git)
    @project.file_attachments.create!(user: @user, node_id: picture.node_id, role: "image", position: 0)
    @project.update_columns(folder_node_id: nil, cover_node_id: picture.node_id)

    assert_empty Project.permitted_cover_ids(@user, [ @project.reload ])
  end

  test "a node of another user is refused, and nil is refused" do
    other = make_owner!(handle: "bob")
    theirs = other.nodes.create!(node_id: SecureRandom.uuid, name: "theirs.stl", kind: "file",
                                 mtime: 1, size: 1)
    # `permits?` is asked about a Node the caller resolved; `deliverable!` is what scopes the
    # lookup to the owner, so the cross-user refusal is asserted through that door too.
    assert_not pub.permits?(nil)
    assert_raises(ActiveRecord::RecordNotFound) { pub.deliverable!(theirs.node_id) }
  end

  test "permits? does not raise for a node at the library root" do
    # `Library::Tree#ancestors_of(nil)` is the shape that made an unguarded `#include?` a
    # NoMethodError. A root-level node simply matches no folder.
    assert_nothing_raised { pub.permits?(@f[:outsider]) }
  end

  test "deliverable! answers the node it permits and refuses everything else the same way" do
    assert_equal @f[:base].node_id, pub.deliverable!(@f[:base].node_id).node_id
    assert_raises(ActiveRecord::RecordNotFound) { pub.deliverable!(@f[:dotfile].node_id) }
    assert_raises(ActiveRecord::RecordNotFound) { pub.deliverable!("no-such-node") }
  end

  # --- the README -------------------------------------------------------------

  test "the README resolves its relative links against the folder's own library path" do
    html = pub.readme.html.to_s

    assert_includes html, "/u/ada/desk-lamp/files/#{@f[:base].node_id}",
                    "base_path must be listing.path, not \"\" — path_index keys on full library paths"
    assert_includes html, "/u/ada/desk-lamp/files/#{@f[:pic].node_id}"
    assert_not_includes html, "https://x.example/p.gif", "an absolute image becomes its alt text (Task B)"
  end

  # --- one "shown" answer (F-S14-1, 2026-10-19) ---------------------------------------------
  #
  # HIDING IS DECIDED BY ANCESTRY, AGAINST THE SAVED LAYOUT: a file is hidden when the depth-one
  # folder it sits under, at ANY depth, is a panel the maker hid. Every DERIVED reader starts from
  # `shown_rows` or asks the same ancestry question of a node it resolved elsewhere, and the
  # thumbnail map is built from what the page PAINTS, so no two of them can answer differently
  # about one file.
  #
  # NESTED ON PURPOSE. `models/deep/` is not a panel; only its depth-one parent is. A rule that
  # asked a file's own folder instead of its ancestry would show every file below. Each reader is
  # asserted beside a VISIBLE control, so no assertion can pass because the reader is empty.
  # The map is asked about a node with a READY, CURRENT row. With no row it would answer nil
  # whatever its input, and the control is what proves the row is current.
  test "a file under a hidden folder, at any depth, is absent from every derived reader and from the thumbnail map" do
    deep = @f[:deep]
    nested_pic = make_file!(@user, "nested.jpg", deep, body: PNG_BYTES)
    board = make_file!(@user, "board.kicad_sch", deep, body: "(kicad_sch (version 1))")
    nested_repo = make_dir!(@user, "fw", deep)
    make_dir!(@user, Library::RepoMetadata::DIR_NAME, nested_repo)
    @project.update_column(:cover_node_id, nested_pic.node_id)
    [ @f[:deep_file], @f[:pic] ].each do |node|
      node.update!(content_hash: "h-#{node.node_id}")
      ready_preview!(@user, node)
    end
    @project.update!(hidden_folder_ids: [ @f[:models].node_id ])
    page = pub

    shown = page.shown_rows.map(&:node_id)
    assert_includes shown, @f[:pic].node_id, "the control: a visible folder's file is shown"
    assert_not_includes shown, @f[:base].node_id
    assert_not_includes shown, @f[:deep_file].node_id
    assert_not_includes page.visible_panels, Project::PanelLayout.folder_key(@f[:models].node_id)
    assert_includes page.visible_panels, Project::PanelLayout.folder_key(@f[:photos].node_id)
    assert_equal %w[README.md driver.kicad_sch firmware/README.md photos/pic.png],
                 page.bundle_files.map(&:path), "nothing under models/ is in the zip, nested files included"
    assert_nil page.bundle_path_for(@f[:deep_file].node_id), "a hidden file has no path in the zip"
    assert_equal "photos/pic.png", page.bundle_path_for(@f[:pic].node_id)
    assert_equal %w[driver.kicad_sch], page.kicad_rows.map { |r| r.node.name }
    assert_includes page.photo_rows.map(&:node_id), @f[:pic].node_id
    assert_not_includes page.photo_rows.map(&:node_id), nested_pic.node_id
    assert_equal [ @f[:firmware].node_id ], page.repo_cards.keys, "the nested repository has no card"
    assert_nil page.cover_node, "a hidden folder's picture is not the hero"
    assert page.thumbs.thumb(@f[:pic].node_id), "the control: a painted file's ready row is in the map"
    assert_nil page.thumbs.thumb(@f[:deep_file].node_id),
               "the map is what the page PAINTS, and a hidden folder's file is painted nowhere"
    # HIDDEN IS NOT UNPERMITTED (spec decision 2). Every nil above is a hidden file, never a refused one.
    [ @f[:deep_file], nested_pic, board ].each { |node| assert page.permits?(node), node.name }
  end

  # HIDING A FOLDER'S PANEL IN THE LAYOUT EDITOR ARRANGES THE MAKER'S PAGE AND PUBLISHES NOTHING:
  # which folders a visitor sees is Project#hidden_folder_ids alone. A fixed panel the layout hides
  # is still hidden from visitors, the control that the layout is being read at all.
  test "a folder hidden in the layout only stays on the visitor's page and in the bundle" do
    key = Project::PanelLayout.folder_key(@f[:models].node_id)
    @project.update!(panels: { "hidden" => [ key, "bom" ] })
    page = pub

    assert page.layout.hidden?(key), "the precondition: the layout does hide the panel"
    assert_includes page.visible_panels, key
    assert page.panel_visible?(key)
    assert_not page.panel_visible?("bom"), "the control: a fixed panel the layout hides stays hidden"
    assert_includes page.shown_rows.map(&:node_id), @f[:deep_file].node_id
    assert_includes page.bundle_files.map(&:path), "models/base.stl"
  end

  # HIDING IS DECIDED FROM THE PROJECT FOLDER DOWN, NEVER FROM THE LIBRARY ROOT (review of #430).
  # A dir ABOVE the project folder can go missing from the catalog while the folder stays live:
  # here `Projects/` is tombstoned. Every row's chain to the root is then broken, and
  # `Library::Tree#ancestors_of` answers nil for the whole walk. A hiding rule that needed that chain
  # read every row as shown. The listing walks DOWN from the folder, so it still holds the hidden
  # folder's files, and they went back into the bundle, the Schematics and Photos panels and the
  # repo cards. Nested files are included, and each reader keeps a visible control.
  test "a missing folder above the project folder does not unhide a hidden folder" do
    board = make_file!(@user, "board.kicad_sch", @f[:models], body: "(kicad_sch (version 1))")
    nested_pic = make_file!(@user, "nested.jpg", @f[:deep], body: PNG_BYTES)
    nested_repo = make_dir!(@user, "fw", @f[:deep])
    make_dir!(@user, Library::RepoMetadata::DIR_NAME, nested_repo)
    @project.update!(hidden_folder_ids: [ @f[:models].node_id ])
    @user.nodes.find_by!(node_id: @f[:folder].parent_node_id).update_columns(deleted: true)
    page = pub

    assert page.listing.available?, "the precondition: the project folder itself is still live"
    assert_nil page.tree.ancestors_of(@f[:models].node_id), "the precondition: the chain to the root is broken"
    assert_includes page.listing.node_ids, board.node_id, "the precondition: the listing still holds the hidden files"
    assert_equal %w[README.md driver.kicad_sch firmware/README.md photos/pic.png], page.bundle_files.map(&:path),
                 "nothing under the hidden models/ is in the zip, nested files included"
    assert_equal %w[driver.kicad_sch], page.kicad_rows.map { |r| r.node.name }
    assert_includes page.photo_rows.map(&:node_id), @f[:pic].node_id
    assert_not_includes page.photo_rows.map(&:node_id), nested_pic.node_id
    assert_equal [ @f[:firmware].node_id ], page.repo_cards.keys, "the nested repository has no card"
  end

  # THE HIDING WALK STOPS ON A CYCLE. A cycle cannot exist on a mount, but rows can hold one
  # (Library::Tree's own guard says why). This walk runs on an anonymous GET, for a cover or an entry
  # photo attached from anywhere in the library, so without its `seen` set one bad pair of rows would
  # hold a Puma thread forever. Bounded, so a missing guard fails here instead of hanging the suite.
  # The first two answers are the control: the same walk does find a depth-one folder.
  test "the hiding walk finds the depth-one folder, and stops on a parent cycle instead of hanging" do
    folder_id = @f[:folder].node_id
    @user.nodes.create!(node_id: "cyc-a", name: "alpha", kind: "dir", parent_node_id: "cyc-b", mtime: 1, size: 0)
    @user.nodes.create!(node_id: "cyc-b", name: "bravo", kind: "dir", parent_node_id: "cyc-a", mtime: 1, size: 0)
    tree = Library::Tree.new(@user)

    assert_equal @f[:models].node_id, Project::Publication.depth_one_dir(@f[:deep].node_id, tree:, folder_node_id: folder_id)
    assert_nil Project::Publication.depth_one_dir(folder_id, tree:, folder_node_id: folder_id),
               "the folder's own root is under no panel"
    assert_nil Timeout.timeout(5) { Project::Publication.depth_one_dir("cyc-a", tree:, folder_node_id: folder_id) }
  end

  # `bom_csv` is Bom::Csv over this page's own BOM lines, with this page as the permission source.
  test "bom_csv renders this page's BOM lines through Bom::Csv with this page" do
    page = pub
    seen = nil
    answer = "csv"
    real = Bom::Csv.singleton_class.instance_method(:render)
    Bom::Csv.singleton_class.define_method(:render) { |lines, p| seen = [ lines, p ]; answer }
    begin
      assert_same answer, page.bom_csv
    ensure
      Bom::Csv.singleton_class.define_method(:render, real)
    end

    assert_operator page.bom_lines.size, :>, 0, "the fixture's BOM has lines, so the pair below is not vacuous"
    assert_same page.bom_lines, seen.first
    assert_same page, seen.last
  end
end
