require "test_helper"

module Web
  # STAGE 4, S4-4 (stories 5.2, 5.8): publishing — the ONE place visibility and licence are set,
  # with the meanings spelled out, the handle claimable inline, the URL copyable, and the unlisted
  # link rotatable. The Publish panel on the project page until 2026-10-26; since then the edit
  # area's Publishing tab (spec 2026-10-26-project-edit-area §3), and every way off it — a save, a
  # refusal, a handle claim, a new link — comes back to the tab.
  #
  # Field names are asserted as RENDERED (§14d): the panel's form is `scope: :project` over a
  # NAMESPACED model, so without it the radios would be named `project[...]` and every save
  # would silently drop them; the inline claim is `scope: :user` for the same reason. The three
  # rendered-form tests that lived in project_publishing_form_test.rb moved here with the controls.
  class PublishingTest < ActionDispatch::IntegrationTest
    PASSWORD = "correct horse battery staple".freeze

    setup do
      @user = User.create!(email: "publish-#{SecureRandom.hex(4)}@example.com",
                           password: PASSWORD, confirmed_at: Time.current)
      sign_in_web!(@user, password: PASSWORD)
      @project = @user.projects.create!(name: "Desk Lamp")
    end

    # --- the panel -----------------------------------------------------------------------------

    test "with a handle the panel offers three visibility rows with their meanings, under the name the controller permits" do
      @user.update!(handle: "chaim")

      get publishing_project_path(@project)

      assert_select "section.publish-panel" do
        assert_select "input[type=radio][name=?]", "project[visibility]", 3
        assert_select "input[type=radio][name=?][value=private][checked=checked]", "project[visibility]"
        assert_select ".publish-option", text: /only you/i
        assert_select ".publish-option", text: /anyone with the link/i
        assert_select ".publish-option", text: /listed at \/explore/i
        assert_select "select[name=?]", "project[license]" do
          assert_select "option[value=?]", "MIT"
          assert_select "option[value=?]", "CERN-OHL-S-2.0"
        end
        assert_select "input[type=hidden][name=return_to][value=publishing]"
      end
    end

    test "with a handle the panel carries no handle form" do
      @user.update!(handle: "chaim")

      get publishing_project_path(@project)

      assert_select "section.publish-panel form[action=?]", settings_handle_path, 0
      assert_select "section.publish-panel input[name=?]", "user[handle]", 0
    end

    # THE TAB IS ONE OF THREE (2026-10-26): the edit area's head, with Publishing current and the
    # other two a click away. The project page's own door into it is Edit (project_page_test.rb).
    test "the Publishing tab wears the edit area's head with its own tab current" do
      get publishing_project_path(@project)

      assert_response :success
      assert_select ".edit-head h1", text: "Desk Lamp"
      assert_select ".edit-head a.edit-done[href=?]", project_path(@project), text: "Done"
      assert_select "nav.edit-tabs a.tab-link.is-active[aria-current=page][href=?]", publishing_project_path(@project),
                    { count: 1, text: "Publishing" }
      assert_select "nav.edit-tabs a.tab-link[href=?]", edit_project_path(@project), text: "Details"
      assert_select "nav.edit-tabs a.tab-link[href=?]", edit_layout_project_path(@project), text: "Page layout"
      assert_select "nav.edit-tabs a[aria-current]", 1
    end

    test "with no handle the panel claims one inline and offers no visibility rows" do
      get publishing_project_path(@project)

      assert_select "section.publish-panel form[action=?]", settings_handle_path do
        assert_select "input[name=?]", "user[handle]"
        assert_select "input[type=hidden][name=project_id][value=?]", @project.slug
      end
      assert_select "section.publish-panel input[type=radio][name=?]", "project[visibility]", 0
    end

    test "a published project shows its URL with a copy control" do
      @user.update!(handle: "chaim")
      @project.update!(visibility: "public")

      get publishing_project_path(@project)

      url = public_project_url(@project.user.handle, @project.slug)
      assert_select ".publish-url[data-controller~=?][data-copy-text-value=?]", "copy", url
      assert_select ".publish-url button[data-action=?]", "copy#copy", text: "Copy"
      assert_select ".publish-panel a[href=?]", preview_project_path(@project), text: "Preview"
    end

    test "an unlisted project shows the token link with copy and a New link button" do
      @user.update!(handle: "chaim")
      @project.update!(visibility: "unlisted")

      get publishing_project_path(@project)

      url = public_project_url("chaim", @project.slug, k: @project.reload.unlisted_token)
      assert_select ".publish-unlisted[data-controller~=?][data-copy-text-value=?]", "copy", url
      assert_select "form[action=?]", project_unlisted_token_path(@project)
    end

    # --- the save ------------------------------------------------------------------------------

    test "publishing names the URL and what became downloadable" do
      @user.update!(handle: "chaim")

      patch project_path(@project), params: { project: { visibility: "public" }, return_to: "publishing" }

      # BACK TO THE TAB, where the new URL now sits beside its Copy button.
      assert_redirected_to publishing_project_path(@project)
      assert_match %r{/u/chaim/desk-lamp}, flash[:notice]
      assert_match(/downloadable/, flash[:notice])
    end

    test "unpublishing says the public page is gone" do
      @user.update!(handle: "chaim")
      @project.update!(visibility: "public")

      patch project_path(@project), params: { project: { visibility: "private" }, return_to: "publishing" }

      assert_match(/private again/, flash[:notice])
    end

    test "a change that is not a visibility change just says it saved, and Details still lands on the page" do
      patch project_path(@project), params: { project: { name: "Lamp" } }
      assert_redirected_to project_path(@project.reload)
      assert_equal "Saved Lamp.", flash[:notice]
    end

    # RE-RENDERED, NOT REDIRECTED (UX audit B3, 2026-11-02): the refusal stays on the tab with its
    # sentence in the form and the typed choice kept, so nothing the maker set is thrown away.
    test "a refusal from the Publishing tab re-renders the tab with the error, not the Details form" do
      patch project_path(@project), params: { project: { visibility: "public" }, return_to: "publishing" }

      assert_response :unprocessable_entity
      # No handle yet, so the tab shows the Claim-handle form rather than the visibility radios; the
      # kept-input half of B3 is pinned with a handle in project_edit_area_test.
      assert_select "section.publish-panel .form-errors[role=alert]", text: /handle/i
      assert_equal "private", @project.reload.visibility
    end

    # --- the unlisted token --------------------------------------------------------------------

    test "New link mints a new token and says the old one stopped working" do
      @user.update!(handle: "chaim")
      @project.update!(visibility: "unlisted")
      before = @project.reload.unlisted_token

      post project_unlisted_token_path(@project)

      assert_redirected_to publishing_project_path(@project)
      assert_not_equal before, @project.reload.unlisted_token
      assert_match(/\A\h{32}\z/, @project.unlisted_token)
      assert_match(/no longer work/, flash[:notice])
    end

    test "the old link stops working the moment it is rotated" do
      @user.update!(handle: "chaim")
      @project.update!(visibility: "unlisted")
      old = @project.reload.unlisted_token

      post project_unlisted_token_path(@project)
      delete destroy_user_session_path

      get public_project_path("chaim", @project.slug, k: old)
      assert_response :not_found
      get public_project_path("chaim", @project.slug, k: @project.reload.unlisted_token)
      assert_response :success
    end

    test "a project that is not unlisted has no link to rotate" do
      @user.update!(handle: "chaim")

      post project_unlisted_token_path(@project)

      assert_redirected_to publishing_project_path(@project)
      assert_match(/unlisted/, flash[:alert])
    end

    # --- the inline handle claim ---------------------------------------------------------------

    test "claiming a handle from the tab returns to the tab" do
      patch settings_handle_path, params: { user: { handle: "chaim" }, project_id: @project.slug }

      assert_redirected_to publishing_project_path(@project)
      assert_equal "chaim", @user.reload.handle
    end

    test "a refused claim from the tab also returns to the tab" do
      patch settings_handle_path, params: { user: { handle: "x" }, project_id: @project.slug }

      assert_redirected_to publishing_project_path(@project)
      assert_match(/Handle/, flash[:alert])
    end

    test "a hash-shaped project_id cannot 500 a claim that already saved" do
      # FOUND IN REVIEW: `params[:project_id]` reached `find_by(slug:)` untyped, so `project_id[a]=1`
      # raised TypeError from return_path — AFTER `current_user.save` had committed the handle. The
      # maker saw a 500 for a claim that in fact succeeded.
      patch settings_handle_path, params: { user: { handle: "chaim" }, project_id: { a: "1" } }

      assert_redirected_to edit_user_registration_path
      assert_equal "chaim", @user.reload.handle
    end

    test "each Copy button sits in a copy controller that also marks the value as its selection fallback" do
      # copy_controller.js's last resort (no clipboard API, execCommand refused — the plain-http
      # self-hosted case its header is written for) SELECTS the `source` target so the maker can
      # copy by hand. A button-only mount has no source and fails silently there.
      @user.update!(handle: "chaim")
      @project.update!(visibility: "public")
      get publishing_project_path(@project)
      assert_select ".publish-url[data-controller~=copy] .mono[data-copy-target=source]", 1

      @project.update!(visibility: "unlisted")
      get publishing_project_path(@project)
      assert_select ".publish-unlisted[data-controller~=copy] .mono[data-copy-target=source]", 1
    end

    test "the warning names the project's ACTUAL folder, not a path rebuilt from its slug" do
      # A discovered project (Project::Discovery) keeps the folder's own name and gets a
      # slugified slug: folder `Projects/Desk Lamp`, slug `desk-lamp`. Permission is granted from
      # the folder NODE (Project::Publication#permits?), so the sentence must name that folder.
      @user.update!(handle: "chaim")
      folder = project_folder_rows!(@user, @project)
      folder.update!(name: "Desk Lamp")

      get publishing_project_path(@project)

      assert_select ".publish-warning .mono", text: "Projects/Desk Lamp"
      assert_select ".publish-warning .mono", text: "Projects/desk-lamp", count: 0
      assert_select ".publish-warning", /attached to the project/
    end

    # --- folders left off the public page -------------------------------------------------------
    #
    # Project#hidden_folder_ids, its own column. The names are asserted as RENDERED (§14d): the
    # empty field and every box must be `project[hidden_folder_ids][]`, the one spelling the
    # controller permits, or a save drops them silently.

    def folders!
      @user.update!(handle: "chaim")
      folder = project_folder_rows!(@user, @project)
      %w[models firmware].to_h do |name|
        [ name, @user.nodes.create!(node_id: SecureRandom.uuid, name:, kind: "dir",
                                    parent_node_id: folder.node_id, mtime: 1, size: 0) ]
      end
    end

    test "the tab lists each subfolder as a box under the name the controller permits, ticked when hidden" do
      dirs = folders!
      @project.update!(hidden_folder_ids: [ dirs["models"].node_id ])

      get publishing_project_path(@project)

      assert_select "form.publish-form fieldset.publish-folders" do
        assert_select "legend", text: "Folders left off the public page"
        assert_select "input[type=hidden][name=?][value='']", "project[hidden_folder_ids][]", 1
        assert_select "input[type=checkbox][name=?]", "project[hidden_folder_ids][]", 2
        assert_select "input[type=checkbox][value=?][checked=checked]", dirs["models"].node_id, 1
        assert_select "input[type=checkbox][value=?]:not([checked])", dirs["firmware"].node_id, 1
        assert_equal %w[firmware models], css_select("label.publish-option span.mono").map(&:text)
        assert_select "p", text: /direct link to one of its files still works/
      end
    end

    test "ticking a folder saves it, and unticking every box saves an empty list" do
      dirs = folders!

      patch project_path(@project), params: { project: { hidden_folder_ids: [ "", dirs["models"].node_id ] },
                                              return_to: "publishing" }
      assert_redirected_to publishing_project_path(@project)
      assert_equal [ dirs["models"].node_id ], @project.reload.hidden_folder_ids

      patch project_path(@project), params: { project: { hidden_folder_ids: [ "" ] }, return_to: "publishing" }
      assert_redirected_to publishing_project_path(@project)
      assert_equal [], @project.reload.hidden_folder_ids
    end

    test "a Details save, which sends no list, leaves the folders as they were" do
      dirs = folders!
      @project.update!(hidden_folder_ids: [ dirs["models"].node_id ])

      patch project_path(@project), params: { project: { name: "Lamp" } }

      assert_redirected_to project_path(@project.reload)
      assert_equal [ dirs["models"].node_id ], @project.hidden_folder_ids
    end

    test "a project with no subfolder renders no folder list" do
      @user.update!(handle: "chaim")
      project_folder_rows!(@user, @project)

      get publishing_project_path(@project)

      assert_select "section.publish-panel form.publish-form", 1
      assert_select "fieldset.publish-folders", 0
      assert_select "input[name=?]", "project[hidden_folder_ids][]", 0
    end

    test "a refused save re-renders the boxes as they were ticked" do
      dirs = folders!

      patch project_path(@project), params: { project: { license: "not-a-licence",
                                                         hidden_folder_ids: [ "", dirs["firmware"].node_id ] },
                                              return_to: "publishing" }

      assert_response :unprocessable_entity
      assert_select "input[type=checkbox][value=?][checked=checked]", dirs["firmware"].node_id, 1
      assert_select "input[type=checkbox][value=?]:not([checked])", dirs["models"].node_id, 1
      assert_equal [], @project.reload.hidden_folder_ids, "nothing was saved"
    end

    test "another maker's slug in project_id falls back to the account page" do
      other = User.create!(email: "other-#{SecureRandom.hex(4)}@example.com", password: PASSWORD,
                           confirmed_at: Time.current)
      theirs = other.projects.create!(name: "Theirs")

      patch settings_handle_path, params: { user: { handle: "chaim" }, project_id: theirs.slug }

      assert_redirected_to edit_user_registration_path
    end
  end
end
