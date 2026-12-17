require "test_helper"
require_relative "../../support/fake_addon_source"

module Web
  class ProjectAttachmentsTest < ActionDispatch::IntegrationTest
    # A page render ENQUEUES (Previews::ThumbnailMap backfills). Recorded, never run, by the :test
    # adapter.
    include ActiveJob::TestHelper

    PASSWORD = "correct horse battery staple".freeze

    setup do
      # A hermetic library for this suite. It pinned embedded chunk until Arc D Part 2; with that
      # backend retired it would otherwise run on the AMBIENT one, which on the s3 leg means real
      # Aws calls (the stub is opt-in per file) and on chunk_remote means a live sync server.
      # What these tests are about is the web layer, not which backend holds the bytes.
      @root = use_fresh_share_library!
    end

    teardown do
      FileLayer.reset!
      FileUtils.remove_entry(@root) if @root&.exist?
    end

    def sign_in(email = "maker@example.com")
      user = User.find_by(email:) ||
             User.create!(email:, password: PASSWORD, confirmed_at: Time.current)
      sign_in_web!(user, password: PASSWORD)
    end

    # Seed a library node + attach it to a project via the model (attach UI is Task 6). THE NODE
    # SITS AT THE ROOT OF THE PROJECT'S FOLDER (its Loose files), minting the folder's rows on first
    # use: since 2026-11-19 an attachment to a file OUTSIDE the folder is not drawn on the page at
    # all (the "Linked from elsewhere" group left), and the tests below need an attached, live file
    # on the page.
    def attach_node(user, project, name:, node_id:, role: "model")
      folder = project.folder_node_id || project_folder_rows!(user, project).node_id
      user.nodes.create!(node_id:, name:, kind: "file", parent_node_id: folder)
      project.file_attachments.create!(user:, node_id:, role:)
    end

    # A node placed INSIDE a folder — the project's own root, or a subfolder created separately
    # with kind: "dir" and passed as `parent`. This is what Project::FolderListing walks, so a
    # test about the tree, Backups, or a repository needs its fixtures here rather than at
    # attach_node's library root. Ensures the project's folder once; the ensure is idempotent
    # (Project#ensure_library_folder!), so calling it once per fixture in a test with several
    # is harmless.
    def folder_file!(user, project, name:, node_id:, parent: nil)
      folder = project.ensure_library_folder!
      user.nodes.create!(node_id:, name:, kind: "file", parent_node_id: parent || folder.node_id)
    end

    # Like attach_node, but the node lives inside the project's folder rather than at the library
    # root, AND an attachment row is created for it — the shape the pre-folder grouping tests
    # already assumed (an attached file, live, counted once). A folder row needs no attachment at
    # all to be listed (folder_file! above covers that), but several existing tests are about the
    # attachment relation surviving the folder split, not just the folder listing on its own.
    def attach_folder_node(user, project, name:, node_id:, role: "model", parent: nil)
      folder_file!(user, project, name:, node_id:, parent:)
      project.file_attachments.create!(user:, node_id:, role:)
    end

    # A subfolder inside the project's own folder, by name — the unit this page now sections by.
    def subfolder!(user, project, name:, node_id: SecureRandom.uuid, parent: nil)
      folder = project.ensure_library_folder!
      user.nodes.create!(node_id:, name:, kind: "dir", parent_node_id: parent || folder.node_id)
    end

    # --- what the last sweep did (stage 4, S4-2) ---------------------------------------------

    # STORY 1.5 — the sweep reports on the page, not only to the log.
    test "the Files section says what the last sweep filed" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      project_folder_rows!(user, project)
      project.update_columns(last_swept_at: 2.hours.ago, last_sweep_moves: 3)

      get project_path(project)

      # "Filed", never "sweep" (2026-11-02, the UX audit's C3): the pass is filing to a maker.
      assert_select "p.sweep-note", /Filed 3 files/
      assert_select "p.sweep-note", /2 hours ago/
      assert_select "p.sweep-note", text: /sweep/i, count: 0
    end

    test "a sweep that moved nothing says nothing" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      project_folder_rows!(user, project)
      project.update_columns(last_swept_at: 2.hours.ago, last_sweep_moves: 0)

      get project_path(project)

      assert_select "p.sweep-note", count: 0
    end

    test "a project with automatic filing off says so where the files are" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      project_folder_rows!(user, project)
      project.update!(autofile: false)

      get project_path(project)

      assert_select "p.sweep-note", /Automatic filing is off/
      assert_select "p.sweep-note a[href=?]", edit_project_path(project)
    end

    # A HUB TILE OPENS THE FILE — its file page, never the Library with the file selected, which is
    # where it went until the owner asked for it to just open (2026-10-20). Both an attached folder
    # file and one nothing attached, because the folder is the relation for the second.
    test "attached files render as tiles opening the file" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      attach_node(user, project, name: "base.stl", node_id: "n-1", role: "model")
      folder = project.folder_node_id
      user.nodes.create!(node_id: "n-lid", name: "lid.stl", kind: "file", parent_node_id: folder)

      get project_path(project)
      assert_response :success
      assert_select ".attachments-panel .files-row .attachment-tile", 2
      assert_select ".files-row .attachment-tile a[href=?]", file_path("n-1")
      assert_select ".files-row .attachment-tile a[href=?]", file_path("n-lid")
      assert_select ".attachment-tile a[href*='selected=']", 0
    end

    # WAS: "degrades to an unavailable placeholder". That placeholder was the bug — a file deleted
    # from the share sat in every project it was attached to forever, as a ⚠️ tile with a Remove
    # button nobody was going to click once per project. It leaves the section now; the row itself is
    # destroyed later by FileAttachment::Reaper, once the tombstone's undo window has closed.
    test "a deleted attached node leaves the project's Files section entirely" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      # Attachment row whose node_id has no live Node (deleted / never present).
      ghost_attachment!(project, user:, node_id: "gone", role: "model", label: "ghost.stl")

      get project_path(project)
      assert_response :success
      assert_select ".attachment-tile", count: 0
      assert_select ".attachment-tile.unavailable", count: 0
      assert_no_match(/ghost\.stl/, response.body)
    end

    # NOT SILENT, and this is the half that keeps "removed" from reading as "my files vanished":
    # the section says how many left and points at the Trash, so a user who deleted one by accident
    # has somewhere to go. It disappears on its own when the reaper clears the rows.
    test "the section says how many attachments left, rather than removing them silently" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      attach_node(user, project, name: "bracket.stl", node_id: "n-live", role: "model")
      ghost_attachment!(project, user:, node_id: "gone", role: "model", label: "ghost.stl")

      get project_path(project)
      assert_select ".attachments-missing", text: /1 attached file no longer in your library/
      assert_select ".attachments-missing a[href=?]", trash_index_path
      # The live one is untouched — this is a filter, not an outage.
      assert_select ".attachment-tile .grid-name", text: "bracket.stl"
    end

    # An "empty" project and a project whose files were all deleted are DIFFERENT SENTENCES. Saying
    # "No files in this project yet" to someone who just deleted four is a lie about what happened.
    test "a project whose every file is gone explains itself instead of reading as empty" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      ghost_attachment!(project, user:, node_id: "gone", role: "model", label: "ghost.stl")

      get project_path(project)
      assert_select ".attachments-missing", text: /1 attached file no longer in your library/
      assert_select "p.muted", text: "No files attached yet.", count: 0
    end

    # --- the Files section (Project::FilesSection) ------------------------------------------

    # `count` files under `parent`, named so their NAME order is the reverse of their DATE order:
    # `<prefix>00` is the OLDEST and sorts first, so a row drawn by name, by id or oldest-first reads
    # a different sequence from the newest-first one these tests pin. Hours apart, never seconds.
    def dated_files!(user, parent, prefix, count, ext: "stl")
      now = Time.current
      Node.insert_all(count.times.map do |i|
        { node_id: "#{prefix}-#{i}", name: format("#{prefix}%02d.#{ext}", i), kind: "file", user_id: user.id,
          parent_node_id: parent.node_id, deleted: false, size: 468 * 1024, created_at: now, updated_at: now }
      end)
      count.times { |i| user.nodes.find_by!(node_id: "#{prefix}-#{i}").update_columns(updated_at: now - (count - i).hours) }
    end

    def tile_names(scope) = css_select("#{scope} .grid-name").map { |el| el.text.strip }

    # THE HEADLINE: one section, Loose first, then a row per subfolder holding its five newest files
    # from anywhere beneath it, newest first, and the rest behind "Show all N" (a native details).
    test "a row draws its five newest files, newest first, and the rest sit behind Show all" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      models = subfolder!(user, project, name: "models", node_id: "d-models")
      dated_files!(user, models, "m", 8)

      get project_path(project)
      assert_response :success

      assert_select ".attachments-panel .files-row[data-folder=?]", "d-models" do
        assert_select ".files-row-head h3 a[href=?]", files_path(folder: "d-models"), text: "models"
        assert_select ".files-row-head .mono.muted", text: "8 files"
        assert_select "details.files-row-more:not([open]) summary .files-row-show", text: "Show all 8"
        assert_select "details.files-row-more summary .files-row-hide", text: "Show fewer"
        assert_select ".files-row-cut", 0
      end
      assert_equal %w[m07.stl m06.stl m05.stl m04.stl m03.stl],
                   tile_names(".files-row[data-folder='d-models'] > .files-row-tiles"),
                   "the five newest, newest first"
      assert_equal %w[m02.stl m01.stl m00.stl], tile_names(".files-row[data-folder='d-models'] details.files-row-more")
      assert_select ".files-row[data-folder='d-models'] .attachment-tile a[href=?]", file_path("m-7")
      assert_select ".files-row[data-folder='d-models'] .attachment-tile .grid-sub", text: "468 KB", count: 8
    end

    # A FILE IN A NESTED FOLDER IS A TILE IN ITS TOP FOLDER'S ROW, and in no other; its sub-line names
    # the folder it sits in beneath the row's own.
    test "a nested file is a tile in its top folder's row, its sub-line naming the inner folder" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      laser = subfolder!(user, project, name: "laser", node_id: "d-laser")
      tiles = subfolder!(user, project, name: "tiles", node_id: "d-tiles", parent: laser.node_id)
      deep = subfolder!(user, project, name: "deep", node_id: "d-deep", parent: tiles.node_id)
      folder_file!(user, project, name: "sign.lbrn2", node_id: "n-sign", parent: laser.node_id).update_columns(size: 2048)
      folder_file!(user, project, name: "tile.svg", node_id: "n-tile", parent: deep.node_id).update_columns(size: 1024)

      get project_path(project)
      assert_response :success

      assert_select ".files-row", 1, "one row for laser, none for a nested folder"
      assert_select ".files-row[data-folder=?]", "d-laser" do
        assert_select ".files-row-head .mono.muted", text: "2 files"
        assert_select ".attachment-tile", text: /tile\.svg.*tiles\/deep/m
      end
      assert_equal "tiles/deep · 1 KB",
                   css_select(".attachment-tile").find { |t| t.text.include?("tile.svg") }.css(".grid-sub").text.strip
      assert_equal "2 KB", css_select(".attachment-tile").find { |t| t.text.include?("sign.lbrn2") }.css(".grid-sub").text.strip,
                   "a file at the row's own folder says only its size"
      assert_select ".grid-name", text: "tile.svg", count: 1
    end

    # THE README IS A FILE, SO IT IS IN LOOSE, and the filing note says why it stays.
    test "README.md is a tile in Loose that says it stays at the project's root" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      folder_file!(user, project, name: "README.md", node_id: "n-readme")

      get project_path(project)
      assert_response :success
      assert_select ".files-row[data-folder=loose]" do
        assert_select ".files-row-head h3", text: "Loose"
        assert_select ".files-row-head .muted", text: "At the top of the folder"
        assert_select ".attachment-tile .grid-name", text: "README.md"
        assert_select ".attachment-tile .tile-note", text: "A README stays at the project's root."
      end
      assert_select "p.loose-note", { count: 0 }, "the README's own note speaks for it; nothing is left to file"
    end

    # ROWS COME MOST RECENTLY CHANGED FIRST, BY THE NEWEST FILE IN EACH, and an empty folder is last.
    # Name order (aaa, mmm, zzz) disagrees with the date order (zzz, aaa) on purpose.
    test "rows come most recently changed first, and an empty folder is last with Empty folder" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      a = subfolder!(user, project, name: "aaa", node_id: "d-aaa")
      subfolder!(user, project, name: "mmm", node_id: "d-mmm")
      z = subfolder!(user, project, name: "zzz", node_id: "d-zzz")
      folder_file!(user, project, name: "a.stl", node_id: "n-a", parent: a.node_id).update_columns(updated_at: 5.hours.ago)
      folder_file!(user, project, name: "z.stl", node_id: "n-z", parent: z.node_id).update_columns(updated_at: 1.hour.ago)

      get project_path(project)
      assert_response :success
      assert_equal %w[d-zzz d-aaa d-mmm], css_select(".files-row").map { |row| row["data-folder"] }
      assert_select ".files-row[data-folder=d-mmm] p.files-row-empty", text: "Empty folder."
      assert_select ".files-row[data-folder=d-mmm] .files-row-head .mono.muted", text: "0 files"
      assert_select "p.muted", text: /No files in this project yet/, count: 0
    end

    test "a root repository keeps its badge, its links and its card in the section's head" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      folder = project.ensure_library_folder!
      user.nodes.create!(node_id: "d-git", name: Library::RepoMetadata::DIR_NAME, kind: "dir", parent_node_id: folder.node_id)
      folder_file!(user, project, name: "main.c", node_id: "n-mainc")

      get project_path(project)
      assert_response :success
      assert_select ".attachments-panel > .panel-head span.badge", text: "repo"
      assert_select ".attachments-panel > .panel-head a[href=?]", repo_commit_path(folder.node_id), text: "Commits"
      assert_select ".attachments-panel > .panel-head a[href=?]", repo_history_path(folder.node_id), text: "History"
      assert_select ".attachments-panel .repo-card", 1
      assert_select ".files-row[data-folder=loose] .grid-name", text: "main.c"
    end

    test "a folder hidden from the public page says so in its row, and only that row" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      subfolder!(user, project, name: "secret", node_id: "d-secret")
      subfolder!(user, project, name: "open", node_id: "d-open")
      project.update!(hidden_folder_ids: [ "d-secret" ])

      get project_path(project)
      assert_select ".files-row[data-folder=d-secret] .files-row-unpublished", text: "Hidden from the public page"
      assert_select ".files-row[data-folder=d-open] .files-row-unpublished", 0
    end

    # WHAT LEFT THE PAGE: folder panels, their frames and click-through, Recently changed, views.
    # `?at[...]` on an old link is a parameter nothing reads, never an error.
    test "no Recently changed row, no folder panel, no frame and no view button; an old at is ignored" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      out = subfolder!(user, project, name: "out", node_id: "d-out")
      itx = subfolder!(user, project, name: "itx", node_id: "d-itx", parent: out.node_id)
      folder_file!(user, project, name: "foot.stl", node_id: "n-foot", parent: itx.node_id)

      [ project_path(project), project_path(project, at: { "d-out" => "d-itx" }), project_path(project) + "?at=junk" ].each do |path|
        get path
        assert_response :success
        assert_select ".recent-files, section.folder-panel, [id^='folder:'], nav.folder-path, .folder-tile", 0
        assert_select ".project-panels turbo-frame", 0
        assert_select "[data-controller~=panel-at]", 0
        assert_select ".attachments-panel .view-toggle", 0
        assert_select ".files-row[data-folder=d-out] .grid-name", text: "foot.stl"
      end
      assert_no_match(/Recently changed/, response.body)
    end

    test "folder files do not get Detach" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      attach_folder_node(user, project, name: "bracket.stl", node_id: "n-bracket", role: "model")

      get project_path(project)
      assert_response :success
      assert_select ".files-row .attachment-tile", 1
      assert_select ".attachment-tile .tile-detach", count: 0
      assert_select ".attachment-tile .tile-meta", count: 0
    end

    # THE CAP IS SHARED BETWEEN ROWS, THE SMALLEST FILLED FIRST: a row the cap cut says so in its
    # control and under its tiles, and a small row beside it is whole. Its newest files are the ones
    # drawn, so the newest one, last by name, is a tile however the names sort.
    test "a row the cap cut says Show N of M and links the folder, and a small row beside it is whole" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      big = subfolder!(user, project, name: "big", node_id: "d-big")
      small = subfolder!(user, project, name: "small", node_id: "d-small")
      dated_files!(user, big, "b", 320)
      dated_files!(user, small, "s", 3)

      get project_path(project)
      assert_response :success
      assert_select ".files-row[data-folder=d-small] .attachment-tile", 3
      assert_select ".files-row[data-folder=d-small] details", 0
      assert_select ".files-row[data-folder=d-big]" do
        assert_select ".files-row-head .mono.muted", text: "320 files"
        assert_select ".attachment-tile", 297
        assert_select "summary .files-row-show", text: "Show 297 of 320"
        assert_select ".files-row-cut", text: /Showing 297 of 320 files\./
        assert_select ".files-row-cut a[href=?]", files_path(folder: "d-big"), text: "Open the folder"
      end
      assert_equal "b319.stl", tile_names(".files-row[data-folder='d-big'] > .files-row-tiles").first
    end

    # THE TILES' THUMBNAILS ARE THE PAGE'S ONE UNION, each row's visible five first, so a file past
    # the old name-ordered cut still gets its preview row on the render that draws it. It is an
    # addon's output, so its menu's "Edit in" needs its id in the one addon-origin lookup too.
    test "the newest file of a folder past FILE_CAP is a tile, and its thumbnail backfills on the first render" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      folder = project_folder_rows!(user, project)
      day_ago = 1.day.ago
      Node.insert_all((Project::FolderListing::FILE_CAP + 1).times.map do |i|
        { node_id: "cap-#{i}", name: format("f%03d.stl", i), kind: "file", user_id: user.id,
          parent_node_id: folder.node_id, deleted: false, size: 5, mtime: 1_000_000_000,
          content_hash: "h-cap-#{i}", current_version_id: "v-cap-#{i}", created_at: day_ago, updated_at: day_ago }
      end)
      last = "cap-#{Project::FolderListing::FILE_CAP}"
      user.nodes.find_by!(node_id: last).update_columns(updated_at: Time.current)
      state = user.addon_states.create!(addon_key: "boxes", name: "shelf box", data: {}, revision: 1)
      state.files.create!(node_id: last, role: "output", position: 0)
      Addons::Source.stub = FakeAddonSource.new(manifests: [
        { "key" => "boxes", "title" => "Box Generator", "icon" => "📦", "description" => "Parametric boxes",
          "api_version" => "1", "entry" => "boxes.js" }
      ])

      get project_path(project)
      assert_response :success
      assert_equal "f300.stl", tile_names(".files-row[data-folder=loose] > .files-row-tiles").first
      assert user.previews.exists?(node_id: last), "a visible tile gets its preview row on the render that draws it"
      assert_select ".files-row .attachment-tile a[data-node-id=?][data-addon-open-url]", last
    ensure
      Addons::Source.reset!
    end

    # THE OTHER CAP. A walk that stops at DIR_CAP subfolders before it has seen a single file must
    # not read as an empty project: the truncation line renders OUTSIDE the empty check.
    test "a walk cut short by DIR_CAP says so even when no file made the list" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      folder = project.ensure_library_folder!
      now = Time.current
      Node.insert_all((Project::FolderListing::DIR_CAP + 1).times.map do |i|
        { node_id: "dcap-#{i}", name: format("sub%03d", i), kind: "dir", user_id: user.id,
          parent_node_id: folder.node_id, deleted: false, created_at: now, updated_at: now }
      end)

      get project_path(project)
      assert_response :success
      assert_select "p.muted", text: /No files in this project yet/, count: 0
      assert_select ".attachments-truncated", text: /Not every subfolder was listed/
      assert_select ".attachments-truncated", text: /Showing/, count: 0
      assert_select ".attachments-truncated a[href=?]", files_path(folder: folder.node_id)
    end

    # LINKED IS A FOLDER QUESTION, NOT A LIST QUESTION: an attached file the section's cap leaves off
    # is still in the folder, so no phantom "linked" group stands for it; its row says it was cut.
    test "an attached file past the cap is in the folder, not linked" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      folder = project.ensure_library_folder!
      now = Time.current
      Node.insert_all((Project::FolderListing::FILE_CAP + 1).times.map do |i|
        { node_id: "cap-#{i}", name: format("f%03d.stl", i), kind: "file", user_id: user.id,
          parent_node_id: folder.node_id, deleted: false, created_at: now, updated_at: now }
      end)
      project.file_attachments.create!(user:, node_id: "cap-#{Project::FolderListing::FILE_CAP}", role: "model")

      get project_path(project)
      assert_response :success
      assert_select ".attachment-group-head", text: /Linked/, count: 0
      assert_select ".files-row[data-folder=loose] .files-row-cut", text: /Showing 300 of 301 files/
    end

    # NO "LINKED FROM ELSEWHERE" (2026-11-19, the owner's call): a file attached to the project but
    # living outside its folder is not drawn on the page at all.
    test "a file attached from outside the folder is not drawn" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      folder = project_folder_rows!(user, project)
      # A FILE OF THE FOLDER'S OWN, the control: without one the section says "No files in this project
      # yet" and draws no group at all, so the absence below would hold over a page that never got
      # as far as drawing tiles.
      user.nodes.create!(node_id: "n-home", name: "home.stl", kind: "file", parent_node_id: folder.node_id)
      user.nodes.create!(node_id: "n-away", name: "elsewhere.stl", kind: "file")
      project.file_attachments.create!(user:, node_id: "n-away", role: "model")

      get project_path(project)
      assert_response :success
      assert_select ".attachments-panel .attachment-tile .grid-name", text: "home.stl"
      # NOT `response.body`: the head's cover still falls back to the first attached file wherever it
      # lives (projects/_hero), which is the cover's rule, not a group's.
      assert_select ".attachment-tile .grid-name", text: "elsewhere.stl", count: 0
      assert_no_match "Linked from elsewhere", response.body
      assert_select ".tile-detach, .tile-move", count: 0
    end

    # A GENUINELY EMPTY PROJECT (no folder files, no linked attachments, no subfolders, nothing
    # missing), as opposed to "a project whose every file is gone" above (which HAS a missing
    # attachment and explains itself differently). ensure_library_folder! still runs on #show, so
    # @listing.available? is true and the sentence names the folder path.
    test "a genuinely empty project says so, not that files were attached" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")

      get project_path(project)
      assert_response :success
      assert_select "p.muted", text: /\ANo files in this project yet\./
    end

    # --- attach existing + detach ----------------------------------------------

    test "attach picker lists the user's recent files and searches by name" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      user.nodes.create!(node_id: "f-1", name: "bracket.stl", kind: "file")
      user.nodes.create!(node_id: "f-2", name: "manual.pdf", kind: "file")

      get new_project_attachment_path(project)
      assert_response :success
      assert_select ".picker-result", 2

      get new_project_attachment_path(project), params: { q: "bracket" }
      assert_select ".picker-result", 1
      assert_select ".picker-result", text: /bracket.stl/
    end

    # Each pair shares its prefix, so both halves carry weight: without `ESCAPE '\'` SQLite matches
    # sanitize_sql_like's backslash literally and the search finds nothing; without the sanitizing,
    # `%` and `_` are wildcards and the search finds both. The count is asserted ON ITS OWN, because
    # `text:` filters before `count:` counts — `count: 1, text: "x"` passes with a stray row beside x.
    test "the attach picker's search treats % and _ as literals" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      user.nodes.create!(node_id: "f-pct", name: "100%-infill.stl", kind: "file")
      user.nodes.create!(node_id: "f-num", name: "100-infill.stl", kind: "file")
      user.nodes.create!(node_id: "f-und", name: "m3_8.stl", kind: "file")
      user.nodes.create!(node_id: "f-dash", name: "m3-8.stl", kind: "file")

      get new_project_attachment_path(project), params: { q: "100%" }
      assert_select ".picker-result", 1
      assert_select ".picker-result .picker-name", text: "100%-infill.stl"

      get new_project_attachment_path(project), params: { q: "m3_8" }
      assert_select ".picker-result", 1
      assert_select ".picker-result .picker-name", text: "m3_8.stl"
    end

    test "attach creates a reference with an inferred role" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      user.nodes.create!(node_id: "f-1", name: "bracket.stl", kind: "file")

      assert_difference "project.file_attachments.count", 1 do
        post project_attachments_path(project), params: { node_id: "f-1" }
      end
      assert_equal "model", project.file_attachments.last.role   # .stl -> model
      assert_redirected_to project_path(project)
    end

    test "attach refuses a node the user does not own" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      other = User.create!(email: "z@example.com", password: PASSWORD, confirmed_at: Time.current)
      other.nodes.create!(node_id: "theirs", name: "secret.stl", kind: "file")

      assert_no_difference "FileAttachment.count" do
        post project_attachments_path(project), params: { node_id: "theirs" }
      end
      assert_redirected_to new_project_attachment_path(project)
    end

    test "detach removes the reference but never the library node" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      user.nodes.create!(node_id: "f-1", name: "bracket.stl", kind: "file")
      att = project.file_attachments.create!(user:, node_id: "f-1", role: "model")

      assert_difference "FileAttachment.count", -1 do
        delete attachment_path(att)
      end
      assert user.nodes.present.exists?(node_id: "f-1"), "the library file must survive a detach"
      assert_redirected_to project_path(project)
    end

    test "the photo picker keeps entry_id through a search so photos attach to the entry" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      entry = project.build_log_entries.create!(user:, body: "x")
      user.nodes.create!(node_id: "img-1", name: "clamp.png", kind: "file")

      get new_project_attachment_path(project, entry_id: entry.id, q: "clamp")
      assert_response :success
      assert_select "form.picker-search input[name=entry_id][value=?]", entry.id.to_s
      assert_select ".picker-result form[action=?]", entry_photos_path(entry)
    end

    # --- LightBurn/MillMage backups ----------------------------------------------------------

    # LightBurn and MillMage drop a `<stem>_backup.<ext>` rescue copy beside every project file, so
    # a laser-heavy project's rows would be half rescue copies of the design next to them. They go
    # to their own CLOSED row rather than being dropped: the file is really in the project's folder,
    # and a page that hid it would be lying about what is on disk.
    test "Backups is closed and lists a backup from a subfolder, out of its folder's row" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      laser = subfolder!(user, project, name: "laser", node_id: "d-laser")
      folder_file!(user, project, name: "sign.lbrn2", node_id: "n-sign", parent: laser.node_id)
      folder_file!(user, project, name: "sign_backup.lbrn2", node_id: "n-bak", parent: laser.node_id)
      # WITH THE PROJECT'S STACKS OFF: a backup that stacks with a file beside it joins that stack
      # instead (version_stacks_pages_test.rb). This pins the diversion itself.
      project.update!(stack_versions: false)

      get project_path(project)
      assert_select ".files-row[data-folder=d-laser] .files-row-head .mono.muted", text: "1 file"
      assert_select ".files-row[data-folder=d-laser] .grid-name", text: "sign_backup.lbrn2", count: 0
      assert_select ".attachments-panel .attachment-group details:not([open]) summary", text: /Backups \(1\)/
      assert_select ".attachment-group .attachment-tile .grid-name", text: "sign_backup.lbrn2", count: 1
      assert_select ".attachment-tile .grid-name", text: "sign_backup.lbrn2", count: 1
    end

    # THE NARROWNESS IS THE POINT. A user's own `battery_backup.stl` is not a LightBurn rescue copy,
    # and filing it as one would hide a real design file behind a collapsed section. Both halves of
    # the rule (the suffix AND the extension) have to hold.
    test "a file merely named _backup in another format is not treated as a backup" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      folder_file!(user, project, name: "battery_backup.stl", node_id: "n-bat")

      get project_path(project)
      assert_select "p.loose-note"
      assert_select ".attachment-tile .grid-name", text: "battery_backup.stl"
      assert_select ".attachment-group-head", text: /Backups/, count: 0
      assert_select ".files-row[data-folder=loose] .grid-name", text: "battery_backup.stl"
    end

    # --- pointers (stage 3, S3-1) -----------------------------------------------

    # A STRAY *.ptr POINTER STUB RENDERS NOWHERE — Node.visible_entries excludes it unconditionally
    # (never a scan skip: it stays in the catalog, only hidden from display — see node.rb). The
    # sibling it points at is unaffected.
    test "a .ptr pointer stub beside its real file renders nowhere on the page" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      folder_file!(user, project, name: "bracket.stl", node_id: "n-bracket")
      folder_file!(user, project, name: "bracket.stl.ptr", node_id: "n-ptr")

      get project_path(project)
      assert_response :success
      assert_select ".attachment-tile .grid-name", text: "bracket.stl"
      assert_no_match(/bracket\.stl\.ptr/, response.body)
      assert_select ".loose-note", text: /Loose files are filed into their folders on the next scan/
      # ONE tile, ONE file counted -- the pointer is not a second, merely-hidden row.
      assert_select ".files-row .attachment-tile", 1
      assert_select ".files-row[data-folder=loose] .files-row-head .mono.muted", text: "1 file"
    end

    # --- Tool output (no Generated group since 2026-11-19) -------------------------------

    # THE FIXTURE IDIOM FROM addon_origin_surfaces_test.rb: a AddonState + AddonFile tie a
    # node to a saved addon "thing". A FILE A TOOL MADE IS A FILE IN ITS FOLDER: it draws in that
    # folder's row, and its menu offers the tool.
    test "a generated file draws in its own folder's row, and no Generated group renders" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      models = subfolder!(user, project, name: "models", node_id: "d-models")
      node = folder_file!(user, project, name: "box.svg", node_id: "n-box", parent: models.node_id)
      state = user.addon_states.create!(addon_key: "boxes", name: "shelf box", data: {}, revision: 3)
      state.files.create!(node_id: node.node_id, role: "output", position: 0)
      source = FakeAddonSource.new(manifests: [
        { "key" => "boxes", "title" => "Box Generator", "icon" => "📦", "description" => "Parametric boxes",
          "api_version" => "1", "entry" => "boxes.js" }
      ])
      Addons::Source.stub = source

      get project_path(project)
      assert_response :success
      assert_select ".generated-group", count: 0
      assert_no_match(/Generated \(/, response.body)
      assert_select ".files-row[data-folder=d-models] .attachment-tile .grid-name", text: "box.svg"
      assert_select ".files-row[data-folder=d-models] [data-addon-open-label=?]", "Edit in Box Generator"
    ensure
      Addons::Source.reset!
    end
  end
end
