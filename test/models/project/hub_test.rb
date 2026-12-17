require "test_helper"

# Project::Hub is everything the maker's project page shows, loaded on first use. These pin its
# two rules (a hidden panel's rows are not loaded, one ThumbnailMap call) and what each of the request's options does to it. What the
# page then draws from it is the integration suite's (project_page_test.rb and its neighbours).
class Project::HubTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "hub-#{SecureRandom.hex(4)}@example.com",
                         password: "correct horse battery staple", confirmed_at: Time.current)
    @project = @user.projects.create!(name: "Lamp")
    @folder = project_folder_rows!(@user, @project)
  end

  def dir!(name, parent: @folder)
    @user.nodes.create!(node_id: SecureRandom.uuid, name:, kind: "dir", parent_node_id: parent.node_id,
                        mtime: 1, size: 0)
  end

  def file!(name, parent: @folder)
    @user.nodes.create!(node_id: SecureRandom.uuid, name:, kind: "file", parent_node_id: parent.node_id,
                        mtime: 1_700_000_000_000_000_000, size: 1)
  end

  def count_queries
    n = 0
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |_, _, _, _, payload|
      n += 1 unless payload[:name].in?([ "SCHEMA", "TRANSACTION" ]) || payload[:sql].start_with?("PRAGMA")
    end
    yield
    n
  ensure
    ActiveSupport::Notifications.unsubscribe(sub)
  end

  # The house stub helper (user/library_access_test.rb carries the same body; Minitest 6 has no stub).
  def replacing(owner, name, replacement)
    mod = owner.singleton_class
    own = mod.instance_methods(false).include?(name)
    original = mod.instance_method(name)
    mod.define_method(name, &replacement)
    yield
  ensure
    own ? mod.define_method(name, original) : mod.remove_method(name)
  end

  test "hub is a fresh Project::Hub of this project on every call, acting as the project's owner" do
    hub = @project.hub

    assert_instance_of Project::Hub, hub
    assert_same @project, hub.project
    assert_equal @user, hub.user
    refute_same hub, @project.hub, "the hub memoises a request's reads; the accessor must not hold one"
  end

  # THE FILES SECTION IS EVERY FOLDER, over the hub's own listing: the maker hides nothing.
  test "files is the Files section over the hub's listing, every folder in it" do
    models = dir!("models")
    file!("a.stl", parent: dir!("deep", parent: models))
    file!("loose.png")
    @project.update!(hidden_folder_ids: [ models.node_id ])
    hub = @project.hub

    assert_instance_of Project::FilesSection, hub.files
    assert_same hub.files, hub.files
    assert_equal %w[loose.png], hub.files.loose.rows.map { |row| row.node.name }
    assert_equal [ [ "models", %w[a.stl] ] ], hub.files.folders.map { |f| [ f.name, f.rows.map { |r| r.node.name } ] },
                 "a folder hidden from visitors is still the maker's"
  end

  # STACKING IS THE PROJECT'S ONE SETTING: on, the section's rows and every backup are stacked in one
  # result; off, nothing is, whatever the files are named.
  test "stacks are made over the section's rows and the backups only while the project stacks" do
    models = dir!("models")
    file!("lid v1.stl", parent: models)
    file!("lid v2.stl", parent: models)
    file!("lid_backup.lbrn2", parent: models)

    @project.update!(stack_versions: true)
    assert_equal 1, @project.hub.stacks.stacks.size
    @project.update!(stack_versions: false)
    assert_empty @project.hub.stacks.stacks
  end

  # The gates the editor's ghost panels depend on: there a hidden panel is drawn, so its reader is
  # asked, and what keeps the ghost quiet (and free) is the reader answering empty by itself.
  test "a hidden panel's readers answer empty and run no query" do
    @user.suppliers.create!(name: "Acme")
    @project.tasks.create!(user: @user, title: "Cut the base")
    shown = @project.hub
    assert_equal [ "Acme" ], shown.suppliers.map(&:first), "the control: shown, the reader does load"

    @project.update!(panels: { "hidden" => %w[bom wiring releases calculations readme] })
    hub = @project.hub(editing: true)
    hub.panel_layout
    hub.listing

    queries = count_queries do
      assert_nil hub.bom
      assert_empty hub.bom_lines
      assert_empty hub.bom_lines_shown
      assert_empty hub.items
      assert_empty hub.suppliers
      assert_empty hub.releases
      assert_empty hub.release_tokens
      assert_empty hub.release_repos
      assert_empty hub.connections
      assert_empty hub.calculations
    end
    assert_equal 0, queries, "a hidden panel's reader ran a query"
    assert_equal 1, hub.tasks.size, "tasks are never skipped, whatever the layout hides"
  end

  test "an empty on-demand panel is absent, unless it holds a row or add opens it; the editor has none" do
    assert_equal Project::Hub::ON_DEMAND, @project.hub.absent_panels

    @project.tasks.create!(user: @user, title: "Cut the base")
    assert_equal Project::Hub::ON_DEMAND - %w[tasks], @project.hub.absent_panels
    assert_equal Project::Hub::ON_DEMAND - %w[tasks bom], @project.hub(add: "bom").absent_panels

    [ "photos", "nope", [ "bom" ], nil ].each do |add|
      assert_equal Project::Hub::ON_DEMAND - %w[tasks], @project.hub(add:).absent_panels, "add #{add.inspect}"
    end

    @project.update!(panels: { "hidden" => %w[wiring] })
    refute_includes @project.hub.absent_panels, "wiring", "hidden is not absent: nothing offers it back"
    assert_empty @project.hub(editing: true).absent_panels
  end

  test "an attachment whose file left the library is counted, not listed" do
    live = file!("a.png")
    @project.file_attachments.create!(user: @user, node_id: live.node_id, role: "image")
    ghost_attachment!(@project, user: @user, node_id: "gone", role: "image")
    hub = @project.hub

    assert_equal [ live.node_id ], hub.attachments.map(&:node_id)
    assert_equal 1, hub.missing_attachment_count
    assert_equal [ live.node_id ], hub.page_nodes.keys
  end

  test "the cover is a node only while it is live" do
    live = file!("cover.png")
    @project.update!(cover_node_id: live.node_id)
    assert_equal live, @project.hub.cover_node

    live.update!(deleted: true)
    assert_nil @project.reload.hub.cover_node
  end

  test "every thumbnail the page paints comes from one ThumbnailMap call, the section's tiles first" do
    picture = file!("photo.png")
    model = file!("part.stl", parent: dir!("models"))
    calls = []
    real = Previews::ThumbnailMap.method(:for)

    replacing(Previews::ThumbnailMap, :for, ->(user, ids) { calls << ids; real.call(user, ids) }) do
      hub = @project.hub
      hub.page_thumbs
      hub.readme(image_link: ->(_id) { })
      hub.page_thumbs

      assert_equal 1, calls.size
      assert_equal hub.files.rows.map(&:node_id), calls.first.first(hub.files.rows.size)
    end
    assert_includes calls.first, picture.node_id
    assert_includes calls.first, model.node_id
  end

  # A LOG PHOTO USUALLY LIVES OUTSIDE THE FOLDER, so no tile puts it in the union: it has its own
  # term. Only the live entry photo, since a dead one is drawn by nothing.
  test "the union holds the Log's live photos, every tile, and, in the editor, every image in the folder" do
    outside = @user.nodes.create!(node_id: SecureRandom.uuid, name: "bench.jpg", kind: "file",
                                  mtime: 1, size: 5, content_hash: "h-bench")
    gone = @user.nodes.create!(node_id: SecureRandom.uuid, name: "old.jpg", kind: "file",
                               mtime: 1, size: 5, deleted: true)
    entry = @project.build_log_entries.create!(user: @user, body: "glued", logged_at: Time.current)
    entry.file_attachments.create!(user: @user, node_id: outside.node_id, role: "image")
    entry.file_attachments.create!(user: @user, node_id: gone.node_id, role: "image")
    models = dir!("models")
    deep = file!("render.png", parent: dir!("deep", parent: models))
    calls = []
    real = Previews::ThumbnailMap.method(:for)

    replacing(Previews::ThumbnailMap, :for, ->(user, ids) { calls << ids; real.call(user, ids) }) do
      @project.hub.page_thumbs
      @project.hub(editing: true).page_thumbs
    end

    page, editor = calls
    assert_includes page, outside.node_id, "the Log's photo is painted on the page"
    refute_includes page, gone.node_id, "a dead photo is drawn by nothing"
    assert_includes page, deep.node_id, "a file in a nested folder is a tile in its top folder's row"
    assert_includes editor, deep.node_id, "and the editor's cover picker draws it"
  end

  test "the files that carry the right-click menu are every tile, backups included, once each" do
    loose = file!("loose.stl")
    nested = file!("part.stl", parent: dir!("deep", parent: dir!("models")))
    backup = file!("box_backup.lbrn2")
    hub = @project.hub

    assert_equal [ loose.node_id, nested.node_id, backup.node_id ].sort, hub.menu_node_ids.sort
    assert_equal hub.menu_node_ids.uniq, hub.menu_node_ids
  end
end
