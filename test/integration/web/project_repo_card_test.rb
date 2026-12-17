require "test_helper"
require "support/git_repo_fixture"

module Web
  # STAGE 3, S3-2: the repository card on a project's page — the latest commit, the current tag,
  # links to the commit and history pages — drawn for the project's own folder when it is a working
  # tree. A repository in a subfolder has no card: its Files row says "repo" and links Commits and
  # History. The README is its own panel (readme_panel_test.rb; the rendering rules, readme_test.rb).
  class ProjectRepoCardTest < ActionDispatch::IntegrationTest
    include GitRepoFixture

    # A FRESH SHARE LIBRARY PER TEST, PINNED BEFORE ANY FIXTURE RUNS. make_project_repo! calls
    # ensure_library_folder! -- a real mkdir through the port -- before it first reads
    # library_root (which would pin share lazily), so on the ambient s3 and chunk_remote legs the
    # mkdir hit the stub bucket (Forbidden) and the sync server's provisioning (refused): seven
    # errors per leg, green on share (found by the full gate, 2026-09-05). Same setup as
    # repo_history_flow_test.rb.
    setup { @library = use_fresh_share_library! }

    PASSWORD = "correct horse battery staple".freeze

    def sign_in(email = "maker@example.com")
      user = User.find_by(email:) ||
             User.create!(email:, password: PASSWORD, confirmed_at: Time.current)
      sign_in_web!(user, password: PASSWORD)
    end

    # A real git repository INSIDE the project's own folder (Projects/<slug>/<name>), committed
    # once, reconciled into the catalog. NOT GitRepoFixture#make_repo! — that method resolves its
    # return Node with a bare `name:` lookup and no parent, which cannot tell a nested repo from a
    # same-named top-level one; this fixture is local to this file rather than widening a shared
    # helper every other git test also uses (`library_root` and `Library::ScanJob` come from
    # GitRepoFixture, included above).
    def make_project_repo!(user, project, name: "firmware", files: { "README.md" => "# Firmware\n" }, tags: [], annotated_tags: [])
      folder = project.ensure_library_folder!
      dir = File.join(library_root, "Projects", project.slug, name)
      FileUtils.mkdir_p(dir)
      repo = Rugged::Repository.init_at(dir)
      files.each do |rel, body|
        FileUtils.mkdir_p(File.dirname(File.join(dir, rel)))
        File.write(File.join(dir, rel), body)
      end

      index = repo.index
      files.each_key { |rel| index.add(path: rel, oid: Rugged::Blob.from_workdir(repo, rel), mode: 0o100644) }
      index.write
      who = { name: "Seed", email: "seed@example.com", time: Time.at(1_700_000_000) }
      oid = Rugged::Commit.create(repo, tree: index.write_tree(repo), message: "Bring up the initial firmware",
                                  parents: [], update_ref: "HEAD", author: who, committer: who)
      tags.each { |t| repo.tags.create(t, oid) }
      annotated_tags.each { |t| repo.tags.create(t, oid, message: "Release", tagger: who) }

      Library::ScanJob.new.perform(user_id: user.id)
      user.nodes.present.find_by!(parent_node_id: folder.node_id, name:, kind: "dir")
    end

    # THE PROJECT'S OWN FOLDER AS THE REPOSITORY (stage 4, S4-1): `git init` at Projects/<slug>
    # itself — the shape every real repository on the share deployment has, and the one
    # Project::FolderListing#collect_dirs could not see (it flags CHILDREN, so the root
    # answered repo? nowhere). No FileUtils.mkdir_p: ensure_library_folder! already made the
    # directory, and init_at is happy to be handed an existing one.
    def make_root_repo!(user, project, files: { "README.md" => "# Lamp\n\nA lamp.\n" }, tags: [], annotated_tags: [])
      folder = project.ensure_library_folder!
      dir = File.join(library_root, "Projects", project.slug)
      repo = Rugged::Repository.init_at(dir)
      files.each do |rel, body|
        FileUtils.mkdir_p(File.dirname(File.join(dir, rel)))
        File.write(File.join(dir, rel), body)
      end
      index = repo.index
      files.each_key { |rel| index.add(path: rel, oid: Rugged::Blob.from_workdir(repo, rel), mode: 0o100644) }
      index.write
      who = { name: "Seed", email: "seed@example.com", time: Time.at(1_700_000_000) }
      oid = Rugged::Commit.create(repo, tree: index.write_tree(repo), message: "First cut",
                                  parents: [], update_ref: "HEAD", author: who, committer: who)
      tags.each { |t| repo.tags.create(t, oid) }
      annotated_tags.each { |t| repo.tags.create(t, oid, message: "Release", tagger: who) }
      Library::ScanJob.new.perform(user_id: user.id)
      user.nodes.present.find_by!(node_id: folder.node_id)
    end

    # The house mutation-check helper (project_folder_listing_test.rb and project_scan_button_test.rb
    # carry the same body; there is no shared copy in test_helper.rb, so each suite that needs it
    # defines its own). Replaces a SINGLETON method — a class's own `def self.x`, or (as used
    # below) one specific INSTANCE's `capabilities`, since `owner.singleton_class` on a plain
    # object is that object's own eigenclass.
    def replacing(owner, name, replacement)
      mod = owner.singleton_class
      own = mod.instance_methods(false).include?(name)
      original = mod.instance_method(name)
      mod.define_method(name, &replacement)
      yield
    ensure
      own ? mod.define_method(name, original) : mod.remove_method(name)
    end

    test "the card shows the short oid linking to the commit page, the summary and the author" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      root = make_root_repo!(user, project)
      head_oid = Rugged::Repository.new(File.join(library_root, "Projects", "lamp")).head.target_id

      get project_path(project)

      assert_response :success
      assert_select ".repo-card .repo-facts a[href=?]", repo_commit_path(root.node_id), text: head_oid[0, 8]
      assert_select ".repo-card .repo-summary", text: "First cut"
      assert_select ".repo-card .repo-facts", text: /Seed/
      assert_select ".repo-card a[href=?]", repo_commit_path(root.node_id), text: "Commits"
      assert_select ".repo-card a[href=?]", repo_history_path(root.node_id), text: "History"
    end

    test "a lightweight tag and an annotated tag on HEAD both show as badges" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      make_root_repo!(user, project, tags: [ "v1.0.0" ], annotated_tags: [ "release-1" ])

      get project_path(project)

      assert_response :success
      assert_select ".repo-card .repo-facts .badge", text: "v1.0.0"
      assert_select ".repo-card .repo-facts .badge", text: "release-1"
    end

    test "a repo with no tag says 'no tag'" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      make_root_repo!(user, project)

      get project_path(project)

      assert_response :success
      assert_select ".repo-card .repo-facts", text: /no tag/
    end

    # `replacing` fakes ONE instance's `capabilities` rather than switching to the s3 backend:
    # pinning s3 for one test needs the five LIBRARY_S3_* stub knobs (CLAUDE.md §13) for a fact this
    # test is not about. `FileLayer.current` is memoised for the process, so stubbing the CURRENT
    # instance's singleton `capabilities` affects every caller in this request exactly as a real
    # non-local backend would.
    test "when local_worktree? is false, the card names the reason" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      make_root_repo!(user, project)
      fake_caps = FileLayer.current.capabilities.with(local_worktree: false)

      replacing(FileLayer.current, :capabilities, -> { fake_caps }) { get project_path(project) }

      assert_response :success
      assert_select ".repo-card .repo-facts", text: /history is available where the library is a local folder/i
    end

    # A REPOSITORY IN A SUBFOLDER HAS NO CARD: its row in the Files section says "repo" and links
    # Commits and History, and its files are tiles like any folder's.
    test "a repository subfolder's row has repo, Commits and History, and no card" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      repo = make_project_repo!(user, project, files: { "README.md" => "# Firmware\n", "main.c" => "int main;\n" })

      get project_path(project)

      assert_response :success
      assert_select ".repo-card", 0
      assert_select ".files-row[data-folder=?]", repo.node_id do
        assert_select ".files-row-head h3 a[href=?]", files_path(folder: repo.node_id), text: "firmware"
        assert_select ".files-row-head .badge", text: "repo"
        assert_select ".files-row-head a[href=?][data-turbo-prefetch=false]", repo_commit_path(repo.node_id), text: "Commits"
        assert_select ".files-row-head a[href=?][data-turbo-prefetch=false]", repo_history_path(repo.node_id), text: "History"
        assert_select ".grid-name", text: "main.c"
        assert_select ".grid-name", text: "README.md"
      end
    end

    # --- the project's OWN folder as the repository (stage 4, S4-1) ---------------

    test "a project whose own folder is the repository gets the card, Commits and History, and an honest caption" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      # A SECOND ROOT FILE beside the README: the README's tile carries its own note, so a root
      # holding only a README has nothing the caption would speak for.
      root = make_root_repo!(user, project, files: { "README.md" => "# Lamp\n\nA lamp.\n", "main.c" => "int main(void) { return 0; }\n" })

      get project_path(project)

      assert_response :success
      assert_select ".attachments-panel .repo-card .repo-summary", text: "First cut"
      assert_select "#project-readme .markdown h1", text: "Lamp"
      assert_select ".attachments-panel .repo-card .markdown", 0
      assert_select ".attachments-panel .panel-head a[href=?]", repo_commit_path(root.node_id), text: "Commits"
      assert_select ".attachments-panel .panel-head a[href=?]", repo_history_path(root.node_id), text: "History"
      assert_select "p.loose-note", text: /This folder is a git repository/
      assert_select "p.loose-note", text: /filed into their folders/, count: 0
      assert_select ".files-row[data-folder=loose] .grid-name", text: "main.c"
      assert_select ".files-row[data-folder=loose] .grid-name", text: "README.md"
    end

    # A PLAIN FOLDER'S README RENDERS TOO, through the same Readme reader with no git facts
    # — until S4-1 a maker with an ordinary project folder could see their own README only by
    # publishing the project (the public page has rendered one since S3-4).
    test "a plain folder's README renders on the private page, with no git facts and no Commits link" do
      user = sign_in
      project = user.projects.create!(name: "Tray")
      project.ensure_library_folder!
      File.write(File.join(library_root, "Projects", project.slug, "README.md"), "# Tray\n\nWalnut.\n")
      Library::ScanJob.new.perform(user_id: user.id)
      # A LOOSE FILE THE SCAN HAS NOT FILED YET, as a row: the scan files whatever is at the root, so
      # one written before it would already sit in design/ and leave Loose empty.
      user.nodes.create!(node_id: SecureRandom.uuid, name: "cut.svg", kind: "file", mtime: 1, size: 6,
                         parent_node_id: project.reload.folder_node_id)

      get project_path(project)

      assert_response :success
      assert_select "#project-readme .markdown h1", text: "Tray"
      assert_select "#project-readme .repo-facts", count: 0
      assert_select ".attachments-panel .panel-head a", text: "Commits", count: 0
      assert_select "p.loose-note", text: /Loose files are filed into their folders on the next scan/
      # THE README IS A FILE, SO IT IS A TILE IN LOOSE, saying itself that it stays; the caption
      # speaks for `cut.svg`, which the next scan files.
      assert_select ".files-row[data-folder=loose] .files-row-head .mono", text: "2 files"
      assert_select ".files-row[data-folder=loose] .grid-name", text: "cut.svg"
      assert_select ".files-row[data-folder=loose] .attachment-tile", text: /README\.md.*A README stays at the project's root\./m
    end
  end
end
