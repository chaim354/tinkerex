require "test_helper"

# Project::Hub is everything the maker's project page shows, loaded on first use. These pin its
# three rules (no folder row loads before the folders on screen are declared, a hidden panel's rows
# are not loaded, one ThumbnailMap call) and what each of the request's options does to it. What the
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

  # FolderListing#shown! raises once a row has loaded, so reaching `listing` after each of these is
  # the proof that none of them loaded one.
  test "what decides which folders show loads no folder row, so the listing can still declare them" do
    models = dir!("models")
    deep = dir!("deep", parent: models)
    file!("a.stl", parent: deep)
    hub = @project.hub(at: { models.node_id => deep.node_id })

    hub.panel_layout
    hub.draft_panel
    hub.panel_labels
    hub.panel_paths
    hub.panel_at

    assert_nothing_raised { hub.listing }
    assert_equal %w[a.stl], hub.listing.dir(deep.node_id).files.map { |row| row.node.name }
  end

  test "a reader that needs rows declares the folders on screen first, whichever is asked first" do
    models = dir!("models")
    file!("a.stl", parent: models)
    file!("loose.png")

    %i[recent_files stacks page_nodes page_thumbs repo_cards root_card readme_row absent_panels].each do |reader|
      hub = @project.hub
      hub.public_send(reader)
      assert_equal %w[a.stl], hub.listing.dir(models.node_id).files.map { |row| row.node.name }, "#{reader} asked first"
    rescue ArgumentError => e
      flunk "#{reader} asked first: #{e.message}"
    end
  end

  test "at opens the folder a panel names, and anything else leaves the panel at its own folder" do
    models = dir!("models")
    deep = dir!("deep", parent: models)
    file = file!("a.stl", parent: models)
    elsewhere = @user.nodes.create!(node_id: SecureRandom.uuid, name: "Elsewhere", kind: "dir", mtime: 1, size: 0)

    hub = @project.hub(at: { models.node_id => deep.node_id })
    assert_equal({ models.node_id => [ models.node_id, deep.node_id ] }, hub.panel_paths)
    assert_equal({ models.node_id => deep.node_id }, hub.panel_at)

    [ "gone", file.node_id, elsewhere.node_id, models.node_id, [ deep.node_id ], nil ].each do |target|
      assert_empty @project.hub(at: { models.node_id => target }).panel_at, "at #{target.inspect}"
    end
    assert_empty @project.hub(at: "junk").panel_at
    assert_empty @project.hub.panel_at
    assert_empty @project.hub(editing: true, at: { models.node_id => deep.node_id }).panel_at,
                 "the editor opens no folder"
  end

  test "a draft lays its view over the layout in memory and names the panel by the layout's own key" do
    hub = @project.hub(editing: true, draft: [ "attachments", "list" ])

    assert_equal "attachments", hub.draft_panel
    assert_equal "list", hub.panel_layout.view_for("attachments")
    assert_equal "tiles", @project.hub(editing: true).panel_layout.view_for("attachments")
    assert_nil @project.hub(editing: true).draft_panel
    assert_nil @project.reload.panels, "a draft writes nothing"
  end

  test "a draft naming no panel, or a view the panel does not offer, is not found" do
    [ [ "nope", "list" ], [ "attachments", "browser" ], [ "tasks", "list" ], [ "attachments", "" ] ].each do |draft|
      hub = @project.hub(editing: true, draft:)

      assert_raises(ActiveRecord::RecordNotFound, draft.inspect) { hub.draft_panel }
    end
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

  test "every thumbnail the page paints comes from one ThumbnailMap call, the recent row first" do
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
      assert_equal hub.recent_files.map(&:node_id), calls.first.first(hub.recent_files.size)
    end
    assert_includes calls.first, picture.node_id
    assert_includes calls.first, model.node_id
  end

  # A LOG PHOTO USUALLY LIVES OUTSIDE THE FOLDER, and a picture in a browsed folder is drawn by no
  # tile, so neither reaches the union through the tiles: each has its own term. Only the live
  # entry photo, since a dead one is drawn by nothing; the editor's cover picker only in the editor.
  test "the union holds the Log's live photos and, in the editor, every image in the folder" do
    outside = @user.nodes.create!(node_id: SecureRandom.uuid, name: "bench.jpg", kind: "file",
                                  mtime: 1, size: 5, content_hash: "h-bench")
    gone = @user.nodes.create!(node_id: SecureRandom.uuid, name: "old.jpg", kind: "file",
                               mtime: 1, size: 5, deleted: true)
    entry = @project.build_log_entries.create!(user: @user, body: "glued", logged_at: Time.current)
    entry.file_attachments.create!(user: @user, node_id: outside.node_id, role: "image")
    entry.file_attachments.create!(user: @user, node_id: gone.node_id, role: "image")
    models = dir!("models")
    deep = file!("render.png", parent: dir!("deep", parent: models))
    # A browsed panel draws no tile and leaves the recent row, so only the picker can paint it.
    @project.update!(panels: { "views" => { Project::PanelLayout.folder_key(models.node_id) => "browser" } })
    calls = []
    real = Previews::ThumbnailMap.method(:for)

    replacing(Previews::ThumbnailMap, :for, ->(user, ids) { calls << ids; real.call(user, ids) }) do
      @project.hub.page_thumbs
      @project.hub(editing: true).page_thumbs
    end

    page, editor = calls
    assert_includes page, outside.node_id, "the Log's photo is painted on the page"
    refute_includes page, gone.node_id, "a dead photo is drawn by nothing"
    refute_includes page, deep.node_id, "no tile and no picker draws it outside the editor"
    assert_includes editor, deep.node_id, "the cover picker draws it"
  end

  test "the files that carry the right-click menu are the recent row and the tiles, once each" do
    loose = file!("loose.stl")
    hub = @project.hub

    assert_includes hub.menu_node_ids, loose.node_id
    assert_equal hub.menu_node_ids.uniq, hub.menu_node_ids
  end
end
