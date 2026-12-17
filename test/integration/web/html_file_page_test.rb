require "test_helper"
require "support/public_fixture"

module Web
  # AN HTML FILE'S PAGE, SERVER HALF (2026-11-19; docs/superpowers/specs/2026-11-19-embedded-files-design.md):
  # the maker's file page and a visitor's run an HTML file in the sandboxed frame. The sandbox door
  # itself is SandboxTest; the frame's isolation in a real browser is
  # test/system/html_file_sandbox_test.rb. (These tests lived in file_embed_test.rb until the File
  # block and its embed pages left, 2026-12-11.)
  #
  # PINNED TO SHARE ON EVERY LEG (markdown_file_page_test.rb's reason): these pages and the door read
  # REAL BYTES through the port.
  class HtmlFilePageTest < ActionDispatch::IntegrationTest
    include PublicFixture

    VIEWER = "<!doctype html><title>Case</title><p>three.js goes here</p>\n".freeze

    setup do
      @root = use_fresh_share_library!
      @user = make_owner!(handle: "maker-#{SecureRandom.hex(3)}")
      sign_in_as(@user)
      @project = @user.projects.create!(name: "PC Case")
      @folder = make_project_folder!(@user, @project)
      @viewer_dir = make_dir!(@user, "viewer", @folder)
      @html = file!("case.html", @viewer_dir, VIEWER)
      @sheet = file!("cut list.xlsx", @folder, "PK")
    end

    def file!(name, parent, body)
      node = create_node!(@user, node_id: SecureRandom.uuid, name:, kind: "file", parent_node_id: parent&.node_id,
                                 mtime: 1, size: body.bytesize, content_hash: Digest::SHA256.hexdigest(body))
      @root.join(node.storage_path).binwrite(body)
      node
    end

    # The sandbox frame on the page, and its URL actually serving the file under the enforcing policy.
    def assert_sandbox_frame(scope = "")
      frame = css_select("#{scope} iframe.preview-html".strip).first
      assert frame, "no sandbox frame#{" in #{scope}" if scope.present?}"
      sandbox = frame["sandbox"].to_s.split
      assert_includes sandbox, "allow-scripts"
      assert_not_includes sandbox, "allow-same-origin", "the frame must never get this app's origin back"
      assert_equal HtmlSandbox::PERMISSIONS, frame["sandbox"], "the attribute and the header grant the same"
      assert frame["src"].start_with?("/sandbox/"), frame["src"]
      frame["src"]
    end

    test "an HTML file's page runs it in the sandboxed frame, Rendered pressed and Source one press away" do
      get file_path(@html.node_id)
      assert_response :success

      assert_select ".html-view .view-toggle[role=group]" do
        assert_select "button.active[aria-pressed=true][data-markdown-view-pane-param=rendered]", text: "Rendered"
        assert_select "button[aria-pressed=false][data-markdown-view-pane-param=source]", text: "Source"
      end
      src = assert_sandbox_frame(".html-view .html-rendered")
      # Outside a working tree an .html is read-only (EDITABLE_WITHOUT_HISTORY), so Source is the viewer.
      assert_select ".html-view .markdown-source[hidden] .preview-code[data-controller=codeview]", 1

      get src
      assert_response :success
      assert_equal VIEWER, response.body
      assert_match(/\Asandbox /, response.headers["Content-Security-Policy"])
    end

    test "a file that is not HTML gets no frame and no toggle" do
      get file_path(@sheet.node_id)
      assert_response :success
      assert_select ".html-view", 0
      assert_select "iframe.preview-html", 0
    end

    test "a visitor's file page runs an HTML file too" do
      @project.update!(visibility: "public")
      reset! # a stranger: no session

      get public_file_view_path(@user.handle, @project.slug, @html.node_id)
      assert_response :success
      src = assert_sandbox_frame(".html-view")
      assert_no_private_urls

      get src
      assert_response :success
      assert_equal VIEWER, response.body
    end
  end
end
