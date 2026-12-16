require "test_helper"

module Web
  # The panels door's Reset and its owner check, and what a project page draws from a stored layout
  # that still names views. Save's document write is tested in project_layout_editor_test.rb.
  class ProjectPanelsTest < ActionDispatch::IntegrationTest
    PASSWORD = "correct horse battery staple".freeze

    setup do
      @user = User.create!(email: "panels-#{SecureRandom.hex(4)}@example.com",
                           password: PASSWORD, confirmed_at: Time.current)
      sign_in_web!(@user, password: PASSWORD)
      @project = @user.projects.create!(name: "Desk Lamp")
    end

    # Two depth-one subfolders, one of them a working tree, each holding one file. Bare
    # `nodes.create!` rows under `project_folder_rows!`: no port write anywhere, so this reads the
    # same on all three legs.
    def seed_folders!(project = @project)
      folder = project_folder_rows!(@user, project)
      models = @user.nodes.create!(node_id: "d-models", name: "models", kind: "dir",
                                   parent_node_id: folder.node_id)
      firmware = @user.nodes.create!(node_id: "d-firmware", name: "firmware", kind: "dir",
                                     parent_node_id: folder.node_id)
      @user.nodes.create!(node_id: "d-git", name: Library::RepoMetadata::DIR_NAME, kind: "dir",
                          parent_node_id: firmware.node_id)
      @user.nodes.create!(node_id: "f-base", name: "base.stl", kind: "file",
                          parent_node_id: models.node_id, size: 10, mtime: 1_000_000_000)
      @user.nodes.create!(node_id: "f-main", name: "main.c", kind: "file",
                          parent_node_id: firmware.node_id, size: 10, mtime: 1_000_000_000)
      [ Project::PanelLayout.folder_key("d-models"), Project::PanelLayout.folder_key("d-firmware") ]
    end

    # --- a stored layout that names views ---------------------------------------------------------

    # A ROW SAVED WHILE PANELS HAD VIEWS still holds `panels["views"]`, and nothing rewrites it. The
    # page and the editor both ignore it: every panel draws tiles, the working tree included, no
    # panel offers a view button, and Files and a folder panel still draw their version stacks
    # (Project::PanelLayout.stacks?, by key).
    test "a stored list and browser view draw tiles, stacks and no view buttons, on the page and in the editor" do
      models, firmware = seed_folders!
      # A FILE AND ITS NEXT VERSION, in the models folder and loose at the project folder's root, so
      # each of the two kinds of panel that stacks has a stack to draw.
      @user.nodes.create!(node_id: "f-base-v2", name: "base v2.stl", kind: "file",
                          parent_node_id: "d-models", size: 10, mtime: 1_000_000_000)
      root = @project.reload.folder_node_id
      @user.nodes.create!(node_id: "f-lamp", name: "lamp.stl", kind: "file", parent_node_id: root, size: 10, mtime: 1_000_000_000)
      @user.nodes.create!(node_id: "f-lamp-v2", name: "lamp v2.stl", kind: "file", parent_node_id: root, size: 10, mtime: 1_000_000_000)
      @project.update!(panels: { "views" => { "attachments" => "list", models => "list", firmware => "browser" } })

      [ project_path(@project), edit_layout_project_path(@project) ].each do |path|
        get path
        assert_response :success

        assert_select "section.folder-panel[id=?] .attachments-grid .attachment-tile .grid-name", firmware, { text: "main.c" },
                      "the working tree draws its file as a tile at #{path}"
        assert_select "section.folder-panel[id=?] .attachments-grid .stack-item", models, { count: 1 },
                      "the models panel draws base.stl and its next version as one stack at #{path}"
        assert_select "section#attachments .attachment-group .attachments-grid .stack-item", { count: 1 },
                      "Files draws the loose lamp.stl and its next version as one stack at #{path}"
        assert_select "section#attachments .attachments-grid", { minimum: 1 }, "Files draws tiles at #{path}"
        assert_select ".repo-browser, [data-controller~=filebrowser]", { count: 0 }, "no column browser at #{path}"
        assert_select "input[name^='view['], [data-view]", { count: 0 }, "no view button at #{path}"
        assert_select ".panel-head .view-toggle", { count: 0 }, "no panel head holds a toggle at #{path}"
      end
    end

    # --- reset ----------------------------------------------------------------------------------

    test "Reset removes the override rather than writing the defaults into the row" do
      @project.update!(panels: { "hidden" => %w[bom] })

      delete project_panels_path(@project)

      assert_redirected_to project_path(@project)
      assert_equal "Reset the page layout to the defaults.", flash[:notice]
      assert_nil @project.reload[:panels], "reset must clear the column, not write the defaults into it"
      assert @project.panel_layout.visible?("bom"), "the default hides nothing"
    end

    # --- the owner's door -----------------------------------------------------------------------

    test "the door is another user's 404 and a signed-out visitor's redirect" do
      other = User.create!(email: "other-#{SecureRandom.hex(4)}@example.com",
                           password: PASSWORD, confirmed_at: Time.current)
      theirs = other.projects.create!(name: "Theirs")
      draft = { layout: 1, panels: [ { key: "tasks", hidden: true, width: "half" } ] }.to_json

      # NOT `assert_raises`: config.action_dispatch.show_exceptions is `:rescuable` in the test
      # env, so `find_by!`'s RecordNotFound is RENDERED as 404 rather than raised out of the
      # request — cross_user_authorization_test.rb's own idiom, which asserts the response.
      patch project_panels_path(theirs), params: { layout: draft }
      assert_response :not_found
      assert_nil theirs.reload[:panels], "a non-owner's write must not touch the row"

      delete destroy_user_session_path
      patch project_panels_path(@project), params: { layout: draft }
      assert_redirected_to new_user_session_path
    end
  end
end
