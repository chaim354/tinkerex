require "test_helper"

module Web
  class ProjectsFlowTest < ActionDispatch::IntegrationTest
    PASSWORD = "correct horse battery staple".freeze

    # Maker data is backend-neutral, but the detail/list views READ file metadata + capabilities
    # through FileLayer.current. Pin a real backend so a `LIBRARY_BACKEND=share` CI leg (which has
    # no LIBRARY_PATH) doesn't fail these on backend construction — they aren't share tests.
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

    test "requires login" do
      get projects_path
      assert_redirected_to new_user_session_path
    end

    test "index lists live projects in one flat list, empty state otherwise" do
      user = sign_in
      get projects_path
      assert_response :success
      assert_select "h1", "Projects"
      assert_select ".empty"

      user.projects.create!(name: "Desk Lamp", status: "active")
      user.projects.create!(name: "Bench Jig", status: "paused")
      user.projects.create!(name: "Old Rig", status: "archived")
      get projects_path

      # One grid, no per-status sections.
      assert_select ".projects-grid", count: 1
      # A non-archived status is no longer a heading, and a card's badges sit beside its link, never
      # inside it — the card itself carries no badge.
      assert_select ".project-card .badge", count: 0
      assert_select ".project-card .project-name", text: "Desk Lamp"
      assert_select ".project-card .project-name", text: "Bench Jig"
      # Archived projects stay out of the default listing.
      assert_select ".project-card .project-name", text: "Old Rig", count: 0
    end

    # NO STATUS ON THE CARD (2026-12-11, the pared project page): a project is archived or it is not,
    # and the archived ones are their own view. Whatever the column holds — the desktop client still
    # writes all five values — a card wears no status badge, and nothing inside its link.
    test "an index card badges no status, whatever the column holds" do
      user = sign_in
      { "Desk Lamp" => "active", "Bench Jig" => "paused", "Old Clock" => "done", "Someday" => "planning" }
        .each { |name, status| user.projects.create!(name:, status:) }

      get projects_path

      assert_select ".project-tile", 4
      assert_select ".project-tile .badge[class*=status-]", 0
      assert_select ".project-tile .badge", text: /Active|Paused|Done|Planning/, count: 0
      assert_select ".project-card .badge", 0
    end

    # "NEW" MEANS DISCOVERED AND NOT OPENED YET, AND NOTHING ELSE (2026-12-11): it no longer asks the
    # status, so a discovered project the desktop client already moved on is still new to the web
    # until its owner opens it. Opening it clears the mark.
    test "a discovered project reads New until it is opened, whatever its status" do
      user = sign_in
      fresh = user.projects.create!(name: "Fresh", status: "planning")
      moved = user.projects.create!(name: "Moved On", status: "done")
      made = user.projects.create!(name: "Hand Made", status: "planning")
      [ fresh, moved ].each { |p| p.update_columns(discovered_at: 1.hour.ago) }

      get projects_path

      tiles = css_select(".project-tile").index_by { |t| t.at_css(".project-name").text }
      assert_equal [ "New" ], tiles.fetch("Fresh").css(".badge.project-new").map { |b| b.text.strip }
      assert_equal [ "New" ], tiles.fetch("Moved On").css(".badge.project-new").map { |b| b.text.strip }
      assert_empty tiles.fetch(made.name).css(".badge.project-new"), "a project you made is never new"

      get project_path(moved)
      get projects_path
      tiles = css_select(".project-tile").index_by { |t| t.at_css(".project-name").text }
      assert_empty tiles.fetch("Moved On").css(".badge.project-new"), "opening it clears New"
      assert_equal 1, tiles.fetch("Fresh").css(".badge.project-new").size

      # "Not a project" archives a discovered project nobody opened. In the archived view that card
      # is not news.
      fresh.archive!
      get projects_path(archived: 1)
      tiles = css_select(".project-tile").index_by { |t| t.at_css(".project-name").text }
      assert_empty tiles.fetch("Fresh").css(".badge.project-new"), "an archived project is never New"
    end

    # NO EMOJI IN THE INTERFACE: a project with no cover shows the rail's projects icon, which is the
    # glyph the 📦 it replaced stood for. Scoped to the grid — the shell is not this test's business.
    test "a project with no cover shows the projects icon, never an emoji" do
      user = sign_in
      user.projects.create!(name: "Bare")

      get projects_path

      assert_select ".projects-grid .project-card .project-thumb-empty[aria-hidden='true'] svg.rail-icon", 1
      assert_no_match "\u{1F4E6}", css_select(".projects-grid").to_s
    end

    test "index shows only the current user's projects" do
      sign_in("a@example.com").projects.create!(name: "Mine")
      other = User.create!(email: "b@example.com", password: PASSWORD, confirmed_at: Time.current)
      other.projects.create!(name: "Theirs")
      get projects_path
      assert_select ".project-name", text: "Mine"
      assert_select ".project-name", text: "Theirs", count: 0
    end

    # --- create ----------------------------------------------------------------

    test "create a project with valid params" do
      sign_in
      get new_project_path
      assert_response :success
      assert_select "form"

      assert_difference "Project.count", 1 do
        post projects_path, params: { project: { name: "Smart Lamp" } }
      end
      project = Project.order(:created_at).last
      assert_redirected_to project_path(project)
      assert_equal "smart-lamp", project.slug
      follow_redirect!
      assert_select "h1", text: /Smart Lamp/
    end

    test "the new-project form submits params under the key the controller requires" do
      # Regression: form_with model: @project on a NAMESPACED model (Project) scopes fields
      # to `project[...]`, but ProjectsController#create does params.require(:project). The
      # rendered form and the controller must agree, or every create/edit through the UI fails.
      # (The other create test POSTs `project:` directly, so it never exercised the real form.)
      sign_in
      get new_project_path
      assert_response :success
      assert_select "form input[name=?]", "project[name]"
    end

    test "creating through the actual rendered form params succeeds" do
      sign_in
      # Mirror what the browser sends: exactly the fields the form renders, by name.
      assert_difference "Project.count", 1 do
        post projects_path, params: { "project" => { "name" => "Via Form" } }
      end
    end

    test "creating a project ensures a Projects/<slug> library folder and stores its node_id" do
      user = sign_in
      post projects_path, params: { project: { name: "Desk Lamp" } }
      project = user.projects.order(:created_at).last
      assert project.folder_node_id.present?, "the project's folder node_id must be stored"
      folder = user.nodes.present.find_by!(node_id: project.folder_node_id)
      assert_equal "dir", folder.kind
      assert_equal "desk-lamp", folder.name
      assert_equal "Projects", user.nodes.find_by!(node_id: folder.parent_node_id).name
    end

    test "project create still succeeds if the library backend can't make the folder" do
      user = sign_in
      broken = Object.new
      def broken.capabilities = Object.new.tap { |c| def c.port_writable? = true }
      def broken.mkdir(*) = raise(FileLayer::FetchError, "down")
      FileLayer.current = broken
      assert_difference "Project.count", 1 do
        post projects_path, params: { project: { name: "Lamp" } }
      end
      assert_nil user.projects.order(:created_at).last.folder_node_id
    ensure
      FileLayer.reset!
    end

    test "create with a blank name re-renders the form with an error" do
      sign_in
      assert_no_difference "Project.count" do
        post projects_path, params: { project: { name: "" } }
      end
      assert_response :unprocessable_entity
      assert_select "form"
    end

    # --- detail + lifecycle ----------------------------------------------------

    # THE README IS THE DESCRIPTION (2026-12-11, the pared project page): the column stays for the
    # v1 API and the desktop client, and the maker's page never prints it.
    test "show renders the project header and never the stored description" do
      user = sign_in
      project = user.projects.create!(name: "Desk Lamp", status: "active",
                                            description: "A nice lamp")
      get project_path(project)
      assert_response :success
      assert_select "h1", text: /Desk Lamp/
      assert_select ".project-description", count: 0
      # One reader is left, on purpose: "Write a README" starts from the stored description
      # (Readme.template_for). Everywhere else on the page the words are absent.
      page = Nokogiri::HTML(response.body)
      assert_includes page.at_css("textarea.readme-source").text, "A nice lamp"
      page.css("textarea.readme-source").remove
      assert_not_includes page.text, "A nice lamp"
    end

    test "show 404s for another user's project" do
      sign_in("a@example.com")
      other = User.create!(email: "b@example.com", password: PASSWORD, confirmed_at: Time.current)
      p = other.projects.create!(name: "Theirs")
      get project_path(p)   # slug-based path; a's scope has no such slug
      assert_response :not_found
    end

    # STAGE 4, S4-2 (story 4.3): the per-project sweep switch. ASSERTED AS RENDERED (§14d's
    # twice-shipped `scope:` bug) — and the hidden "0" beside it is the half that makes UNCHECKING
    # reach the controller at all: without it an unchecked box sends nothing and `autofile` could
    # never be turned off through the form.
    test "the form offers the sweep switch and the controller reads it" do
      user = sign_in
      project = user.projects.create!(name: "Sweepable")
      get edit_project_path(project)
      assert_select "form.project-form input[name=?][type=checkbox]", "project[autofile]"
      assert_select "form.project-form input[name=?][type=hidden][value=?]", "project[autofile]", "0"

      patch project_path(project), params: { project: { name: project.name, autofile: "0" } }
      refute project.reload.autofile?
    end

    test "edit + update changes fields" do
      user = sign_in
      project = user.projects.create!(name: "Old", status: "planning")
      get edit_project_path(project)
      assert_response :success
      patch project_path(project), params: { project: { name: "New" } }
      project.reload
      assert_equal "New", project.name
      assert_redirected_to project_path(project)
    end

    # THE DESCRIPTION IS NOT THE WEB'S TO WRITE (2026-12-11): the README is the description, and
    # the column belongs to the v1 API, which the desktop client still edits.
    test "update leaves the description column as it was, whatever the form sends" do
      user = sign_in
      project = user.projects.create!(name: "Lamp", description: "From the desktop client.")
      patch project_path(project), params: { project: { name: "Lamp", description: "x" } }
      assert_redirected_to project_path(project)
      assert_equal "From the desktop client.", project.reload.description
    end

    # The same door on the way in: `project_params` serves create too, and a new project made
    # on the web has no description to carry.
    test "create stores no description, whatever the form sends" do
      user = sign_in
      post projects_path, params: { project: { name: "Lamp", description: "x" } }
      assert_nil user.projects.find_by!(name: "Lamp").description
    end

    test "destroy archives (soft) rather than deleting" do
      user = sign_in
      project = user.projects.create!(name: "Done Build", status: "active")
      assert_no_difference "Project.count" do
        delete project_path(project)
      end
      assert_equal "archived", project.reload.status
      assert_redirected_to projects_path
    end

    # --- cover thumbnails ------------------------------------------------------

    test "cover_node_id prefers image, then model, then first attachment, else nil" do
      user = sign_in
      %w[m1 i1 src m2].each { |id| user.nodes.create!(node_id: id, name: "#{id}.bin", kind: "file") }
      project = user.projects.create!(name: "Lamp")
      assert_nil project.cover_node_id

      project.file_attachments.create!(user:, node_id: "m1", role: "model", position: 0)
      project.file_attachments.create!(user:, node_id: "i1", role: "image", position: 1)
      assert_equal "i1", project.reload.cover_node_id, "an image cover wins over a model"

      project.file_attachments.destroy_all
      project.file_attachments.create!(user:, node_id: "src", role: "source_archive", position: 0)
      project.file_attachments.create!(user:, node_id: "m2", role: "model", position: 1)
      assert_equal "m2", project.reload.cover_node_id, "a model wins over a non-image/non-model"
    end

    test "a project card shows a cover cell when it has an attachment" do
      user = sign_in
      project = user.projects.create!(name: "Lamp", status: "active")
      user.nodes.create!(node_id: "c1", name: "cover.png", kind: "file")
      project.file_attachments.create!(user:, node_id: "c1", role: "image")

      get projects_path
      assert_select ".project-card .file-cell[data-node-id=?]", "c1"
    end

    # --- archived view + unarchive ----------------------------------------------

    test "the archived view lists archived projects and links back" do
      user = sign_in
      user.projects.create!(name: "Desk Lamp", status: "active")
      user.projects.create!(name: "Old Rig", status: "archived")

      get projects_path(archived: 1)
      assert_response :success
      assert_select "h1", "Archived projects"
      assert_select ".project-card .project-name", text: "Old Rig"
      assert_select ".project-card .project-name", text: "Desk Lamp", count: 0
    end

    # The Unarchive button must live INSIDE its own card's container, never as a bare sibling of
    # the card. `.projects-grid` is `display: grid`, and every DIRECT child of a grid container
    # becomes its own independent grid item — a bare sibling button is a SECOND grid item per
    # archived project, so auto-placement has no idea it belongs with the card next to it. With
    # 2+ archived projects the button can visually land next to a different project entirely
    # (most visibly once the grid wraps a row). Text-content assertions like the ones above can't
    # see this; only checking the actual container structure can.
    test "each archived card owns its own unarchive button" do
      user = sign_in
      old_rig = user.projects.create!(name: "Old Rig", status: "archived")
      older_rig = user.projects.create!(name: "Older Rig", status: "archived")

      get projects_path(archived: 1)

      # One grid item per project, each a `.project-tile` — never a bare card or a bare button
      # sitting loose as its own grid item.
      tiles = css_select(".projects-grid > .project-tile")
      assert_equal 2, tiles.size, "expected one .project-tile per archived project"
      assert_select ".projects-grid > form", count: 0
      assert_select ".projects-grid > a.project-card", count: 0

      [ old_rig, older_rig ].each do |project|
        tile = tiles.find { |t| t.at_css(".project-name")&.text&.strip == project.name }
        assert tile, "no .project-tile found for #{project.name}"
        # Scoped to THIS tile: the unarchive form for THIS project must be nested inside the same
        # container as its own card, not merely present somewhere on the page.
        assert_select tile, "form[action=?] button", unarchive_project_path(project), text: "Unarchive"
      end
    end

    test "the default index links to the archived view when there are archived projects" do
      user = sign_in
      user.projects.create!(name: "Old Rig", status: "archived")
      get projects_path
      assert_select ".archived-note a", text: "1 archived project"

      user.projects.create!(name: "Older Rig", status: "archived")
      get projects_path
      assert_select ".archived-note a", text: "2 archived projects"
    end

    # Step 0(b): with nothing archived there is nothing to say, so the note must not render at all.
    test "the archived note is absent when nothing is archived" do
      user = sign_in
      user.projects.create!(name: "Desk Lamp", status: "active")
      get projects_path
      assert_select ".archived-note", count: 0
    end

    # Step 0(a): `.present?` would have made "0" truthy and served the ARCHIVED view here.
    test "archived=0 shows the live list, not the archive" do
      user = sign_in
      user.projects.create!(name: "Desk Lamp", status: "active")
      user.projects.create!(name: "Old Rig", status: "archived")

      get projects_path(archived: 0)
      assert_select "h1", "Projects"
      assert_select ".project-card .project-name", text: "Desk Lamp"
      assert_select ".project-card .project-name", text: "Old Rig", count: 0
    end

    test "unarchive returns a project to the live list" do
      user = sign_in
      project = user.projects.create!(name: "Old Rig", status: "archived",
                                            archived_at: Time.current)

      patch unarchive_project_path(project)
      assert_redirected_to projects_path

      project.reload
      assert_equal "active", project.status
      assert_nil project.archived_at

      get projects_path
      assert_select ".project-card .project-name", text: "Old Rig"
    end

    # `config.action_dispatch.show_exceptions = :rescuable` in the test env, so a RecordNotFound
    # from the current_user scoping arrives as a 404 RESPONSE rather than a raised exception —
    # which is why every cross-user test in this suite asserts the status, not an exception.
    test "unarchive cannot reach another user's project" do
      sign_in("a@example.com")
      other = User.create!(email: "b@example.com", password: PASSWORD, confirmed_at: Time.current)
      theirs = other.projects.create!(name: "Theirs", status: "archived")

      patch unarchive_project_path(theirs)
      assert_response :not_found
      assert_equal "archived", theirs.reload.status
    end

    # --- archived or not: the status the web no longer shows or edits ----------

    # The assertion is about the head's WHOLE badge set, not the absence of one class: a page that
    # badged some other state would pass a `.status-archived`-only check.
    test "the detail page shows no badge for a project in the default status" do
      user = sign_in
      project = user.projects.create!(name: "Desk Lamp", status: "planning")
      get project_path(project)
      assert_response :success
      assert_select "h1", "Desk Lamp"
      assert_select ".badge.status-archived", count: 0
      assert_select ".page-title .badge", count: 0
    end

    test "the detail page badges an archived project" do
      user = sign_in
      project = user.projects.create!(name: "Old Rig", status: "archived")
      get project_path(project)
      assert_select ".badge.status-archived", text: "Archived"
    end

    # NO STATUS FIELD (2026-12-11, the pared project page): a project is archived or it is not, and
    # archiving is the Danger zone's button. Asserted on the RENDERED form, new and edit both, with a
    # field the form does render beside it so the absence is not vacuous.
    test "the project form has no status field" do
      user = sign_in
      get new_project_path
      assert_response :success
      assert_select "form.project-form input[name=?]", "project[name]"
      assert_select "form.project-form [name=?]", "project[status]", count: 0

      get edit_project_path(user.projects.create!(name: "Desk Lamp", status: "active"))
      assert_select "form.project-form input[name=?]", "project[name]"
      assert_select "form.project-form [name=?]", "project[status]", count: 0
    end

    # ARCHIVING IS A BUTTON, AND SAVING THE FORM MUST NOT BECOME A SECOND WAY OUT OF IT: saving any
    # other field of an archived project leaves it archived, with its archived_at.
    test "saving an archived project's form leaves it archived" do
      user = sign_in
      project = user.projects.create!(name: "Old Rig", status: "archived",
                                            archived_at: Time.current)

      get edit_project_path(project)
      assert_select "form.project-form [name=?]", "project[status]", count: 0

      patch project_path(project), params: { project: { name: "Old Rig II" } }
      assert_equal "archived", project.reload.status
      assert_not_nil project.archived_at
    end

    # THE WEB DOES NOT WRITE THE STATUS (2026-12-11): `project_params` does not permit it, so a
    # hand-posted value — a live one or `archived` — leaves the column as the v1 API last set it,
    # while the rest of the save still lands. Archive and Unarchive are their own buttons.
    test "a hand-posted status is not applied, and the rest of the save is" do
      user = sign_in
      project = user.projects.create!(name: "Desk Lamp", status: "active")

      patch project_path(project), params: { project: { name: "Desk Lamp II", status: "done" } }
      assert_equal [ "Desk Lamp II", "active" ], project.reload.values_at(:name, :status)

      patch project_path(project), params: { project: { name: "Desk Lamp III", status: "archived" } }
      assert_equal [ "Desk Lamp III", "active" ], project.reload.values_at(:name, :status)
      assert_nil project.archived_at
    end

    test "creating a project names its folder" do
      sign_in
      post projects_path, params: { project: { name: "Smart Lamp" } }

      assert_match(%r{Its folder is Projects/smart-lamp\.}, flash[:notice].to_s)
    end

    # STORY 1.2: "A failed mkdir still says 'Project created.'" (now "Created NAME.") — over a project whose folder does
    # not exist. The two failures are still told apart, FileLayer::FetchError (an unmounted NAS) from
    # FileLayer::UnsupportedOperation (a refused name), but IN WORDS, as a separate alert beside the
    # notice: the class name reached the flash until the UX audit (D13, 2026-11-02), and a maker
    # cannot act on "FileLayer::FetchError". The log still records the class. The broken-port fixture
    # is the one "project create still succeeds if the library backend can't make the folder"
    # already uses, above.
    test "a project whose folder could not be made says so, in words and without the error class" do
      sign_in
      broken = Object.new
      def broken.capabilities = Object.new.tap { |c| def c.port_writable? = true }
      def broken.mkdir(*) = raise(FileLayer::FetchError, "down")
      FileLayer.current = broken

      post projects_path, params: { project: { name: "No Folder" } }

      assert_predicate Project.find_by(slug: "no-folder"), :present?
      assert_equal "Created No Folder.", flash[:notice]
      assert_match(/library could not be reached/i, flash[:alert].to_s)
      refute_match(/FileLayer|Error/, flash[:alert].to_s + flash[:notice].to_s)
    ensure
      FileLayer.reset!
    end

    # --- the Details tab's Danger zone tracks the archived state ---
    #
    # IN THE EDIT AREA since 2026-10-26 (spec 2026-10-26-project-edit-area §3): the ⋯ menu on the
    # project page held these, and they moved behind Edit VERBATIM — the same button_to, routes and
    # confirms. Scoped to `.danger-zone` because the Details form above it ALSO posts to
    # project_path (PATCH through the hidden `_method`), so an unscoped form[action] counts it.

    test "an archived project's Details tab offers unarchive, not archive" do
      user = sign_in
      project = user.projects.create!(name: "Old Rig", status: "archived")

      get edit_project_path(project)
      assert_response :success
      assert_select ".danger-zone form[action=?] button.btn", unarchive_project_path(project), text: "Unarchive"
      # The Archive button posts DELETE to the project itself; it must not render here.
      assert_select ".danger-zone form[action=?]", project_path(project), count: 0
    end

    test "a live project's Details tab offers archive, not unarchive" do
      user = sign_in
      project = user.projects.create!(name: "Desk Lamp", status: "active")

      get edit_project_path(project)
      assert_select ".danger-zone form[action=?] input[name=_method][value=delete]", project_path(project), 1
      assert_select ".danger-zone form[action=?] button.btn.danger", project_path(project), text: "Archive"
      assert_select ".danger-zone form[action=?]", unarchive_project_path(project), count: 0
    end

    test "the Details tab wears the edit area's head with its own tab current, over fields the controller permits" do
      user = sign_in
      project = user.projects.create!(name: "Desk Lamp")

      get edit_project_path(project)

      assert_select ".edit-head h1", text: "Desk Lamp"
      assert_select "nav.edit-tabs a.tab-link.is-active[aria-current=page][href=?]", edit_project_path(project),
                    { count: 1, text: "Details" }
      assert_select "nav.edit-tabs a[aria-current]", 1
      assert_select "nav.edit-tabs a.tab-link[href=?]", publishing_project_path(project), text: "Publishing"
      assert_select "nav.edit-tabs a.tab-link[href=?]", edit_layout_project_path(project), text: "Page layout"
      # §14d: AS RENDERED, never through a nested-hash POST.
      assert_select "form.project-form input[name=?]", "project[name]"
      assert_select "form.project-form [name=?]", "project[description]", count: 0
    end

    # THE HEAD NAMES THE SAVED PROJECT, NOT THE REFUSED FORM: a blank name re-renders Details with
    # the field empty, and an empty h1 (or "Edit  — Tinkerex") would read as the project's name.
    test "a refused Details save keeps the saved name in the head" do
      user = sign_in
      project = user.projects.create!(name: "Desk Lamp")

      patch project_path(project), params: { project: { name: "" } }

      assert_response :unprocessable_entity
      assert_select ".edit-head h1", text: "Desk Lamp"
      assert_select "title", text: /\AEdit Desk Lamp/
    end

    # --- the New badge, first open, and "Stop treating this folder as a project" (stage 4, S4-6) ---

    # STORY 1.1: "no 'new' marker". The badge is the surface on every backend, including for the
    # unattended sweep, which is the only way discovery runs on share/s3.
    test "an auto-created project wears a New badge until its owner opens it" do
      user = sign_in
      auto = user.projects.create!(name: "Tray")
      auto.update_columns(discovered_at: 1.hour.ago)
      user.projects.create!(name: "By Hand")

      get projects_path
      assert_select ".project-tile .badge.project-new", count: 1

      get project_path(auto)
      assert_not_nil auto.reload.opened_at

      get projects_path
      assert_select ".badge.project-new", count: 0
    end

    # `update_column`, so opening a project must NOT reorder the lists that sort by updated_at.
    # Compared with a three-day gap rather than at second resolution: §15 records that a timestamp
    # asserted at `.to_i` was written in the same second as the thing it feared, so the mutation
    # stayed green.
    test "opening a project does not touch updated_at" do
      user = sign_in
      project = travel_to(3.days.ago) { user.projects.create!(name: "Tray") }
      before = project.reload.updated_at

      get project_path(project)

      assert_equal before.to_f, project.reload.updated_at.to_f
      assert_not_nil project.opened_at
    end

    # A PROJECT IS ARCHIVED OR IT IS NOT (2026-12-11): the head's one marker is "Archived". Every
    # other status the desktop client can set renders no badge at all — and neither does publishing,
    # whose sign is the "Public page" link.
    test "the head badges an archived project and nothing else" do
      user = sign_in
      user.update!(handle: "maker")
      %w[planning active paused done].each do |status|
        project = user.projects.create!(name: "P #{status}", status:, visibility: "public")
        get project_path(project)
        assert_select ".project-head a.public-link", text: "Public page"
        assert_select ".project-head .badge", 0, "a #{status} project's head carries no badge"
      end

      archived = user.projects.create!(name: "Shelved", status: "active")
      archived.archive!
      get project_path(archived)
      assert_select ".project-head .badge", 1
      assert_select ".project-head .badge.status-archived", text: "Archived"
    end

    # STORY 1.6: "Archive doubles as the undocumented 'not a project' dismissal."
    test "a discovered project offers Stop treating this folder as a project, and it archives with its own sentence" do
      user = sign_in
      auto = user.projects.create!(name: "Tray")
      auto.update_columns(discovered_at: 1.hour.ago)

      get edit_project_path(auto)
      assert_select ".danger-zone form[action=?] button.btn", project_path(auto, dismiss: 1), text: "Stop treating this folder as a project"
      assert_select ".danger-zone form[data-turbo-confirm*=?]", "won't adopt it as a project again"

      delete project_path(auto, dismiss: 1)
      assert_equal "archived", auto.reload.status
      assert_match(/is not a project/i, flash[:notice].to_s)
      assert_match(/folder stays in your library/i, flash[:notice].to_s)
    end

    test "a hand-made project offers Archive only, with the plain confirm" do
      user = sign_in
      project = user.projects.create!(name: "By Hand")

      get edit_project_path(project)
      assert_select "form[action=?]", project_path(project, dismiss: 1), count: 0
      assert_select ".danger-zone form[data-turbo-confirm=?]", "Archive By Hand?"

      delete project_path(project)
      assert_match(/\AArchived By Hand\./, flash[:notice].to_s)
    end

    # --- a folder that is in the trash is never re-minted (stage 4, S4-6; decision 2) -----------
    #
    # ONE TEST PER DOOR that calls Project#ensure_library_folder!, because "it returns nil
    # now" is a claim about the model and each of these is a claim about a REQUEST (§15: drive the
    # real request). Deleting a project's folder in Finder is the maker's own act; a new empty
    # `Projects/<slug>` appearing behind their back on the next page view was the surprise, and
    # since S4-6 a project's folder can be a folder ANYWHERE, so re-minting would put a second one
    # in a place they never chose.
    #
    # THE FIXTURE IS A REAL SHARE, NOT `project_folder_rows!`, AND THAT IS WHAT MAKES THESE GUARDS
    # WORK. Measured: with rows alone, restoring the old re-minting branch left the page and attach
    # tests GREEN — `Projects/` has no storage_path in a rows-only fixture, so the re-mint raised
    # FileLayer::NotFound and each caller's rescue swallowed it, and the mutation was masked by the
    # fixture rather than caught by the assertion (§15's "a green suite over something that never
    # worked"). Here `Projects/` is a real directory, so a re-mint would SUCCEED — which is the only
    # state in which "it minted nothing" is a claim with weight.

    # A project whose folder the maker deleted in Finder: the bytes are gone from the share and the
    # scan has tombstoned the row, while `Projects/` itself is untouched and writable.
    def folder_in_the_trash!(user, project)
      projects = create_node!(user, node_id: "d-projects", name: Project::Folders::ROOT,
                              kind: "dir", mtime: 1, size: 0)
      folder = create_node!(user, node_id: "d-folder", name: project.slug, kind: "dir",
                            parent_node_id: projects.node_id, mtime: 1, size: 0)
      project.update_column(:folder_node_id, folder.node_id)
      FileUtils.remove_entry(@root.join(folder.storage_path))
      folder.update!(deleted: true)
      folder
    end

    test "the project page says the folder is in the trash, and mints nothing" do
      user = sign_in
      project = user.projects.create!(name: "Tray")
      folder = folder_in_the_trash!(user, project)
      before = user.nodes.count

      get project_path(project)

      assert_response :success
      assert_equal before, user.nodes.count, "looking at a project must not re-mint its folder"
      assert_equal folder.node_id, project.reload.folder_node_id, "and must not repoint it"
      assert_select ".attachments-panel .folder-missing", text: /in the trash or was removed/
      assert_select ".attachments-panel .folder-missing a[href=?]", trash_index_path
      # UPLOAD NEVER TARGETS A FOLDER IN THE TRASH, AND NEVER GUESSES THE ROOT FOR ONE. The project
      # upload route answered this case by landing the file at the library root until F-S21-1
      # retired it. The top bar gets a destination only from a listing that is `available?`, so here
      # it asks with the folder chooser. The chooser and its caption are the same in both upload flows.
      assert_select ".topbar-upload[data-controller=?]", "upload-pick", 1,
                    "no destination: the top bar must ask, not upload into the root"
      assert_select ".topbar-upload button.upload-btn[title=?]", "Choose a folder, then files"
    end

    test "an attach into that project attaches the row and leaves the bytes where they are" do
      user = sign_in
      project = user.projects.create!(name: "Tray")
      folder_in_the_trash!(user, project)
      node = create_node!(user, node_id: "n-loose", name: "loose.stl", kind: "file",
                          mtime: 1_000_000_000, size: 10)
      before = user.nodes.count

      post project_attachments_path(project), params: { node_id: node.node_id }

      assert_response :redirect
      assert_equal 1, project.file_attachments.count, "the ROW is the attachment; the move is separate"
      assert_nil node.reload.parent_node_id, "nothing moved"
      assert_equal before, user.nodes.count, "and no folder was minted to move it into"
    end

    test "unarchiving from the detail page restores the project" do
      user = sign_in
      project = user.projects.create!(name: "Old Rig", status: "archived",
                                            archived_at: Time.current)

      get project_path(project)
      patch unarchive_project_path(project)
      assert_redirected_to projects_path
      assert_equal "active", project.reload.status
    end

    # STAGE 4, S4-7 (story 6.5): the type is chosen here, and ASSERTED ON THE RENDERED FIELD NAME
    # (§14d) rather than through a nested-hash POST, which would pass whatever the form emitted.
    test "the edit form offers the project type under the name the controller permits" do
      user = sign_in
      project = user.projects.create!(name: "Desk Lamp")

      get edit_project_path(project)

      assert_select "form.project-form select[name=?]", "project[kind]"
      assert_select "form.project-form select[name='project[kind]'] option[value=laser]",
                    text: "Laser cutting"
      assert_select "form.project-form select[name='project[kind]'] option[selected=selected][value=other]"
    end

    # VERSION STACKS PER PROJECT (2026-11-24): three answers, the first following the account's
    # default and saying what it is. ASSERTED ON THE RENDERED FIELD NAME (§14d), then posted under it.
    test "the edit page sets the project's version stacks, defaulting to the account's" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      get edit_project_path(project)
      assert_select "form.project-form select[name=?]", "project[stack_versions]" do
        assert_select "option[value='']", text: "Use my default (On)"
        assert_select "option[value='true']", text: "On"
        assert_select "option[value='false']", text: "Off"
        assert_select "option[selected]", text: "Use my default (On)"
      end

      patch project_path(project), params: { project: { name: "Lamp", stack_versions: "false" } }
      assert_equal false, project.reload.stack_versions
      get edit_project_path(project)
      assert_select "select[name='project[stack_versions]'] option[selected]", text: "Off"

      patch project_path(project), params: { project: { name: "Lamp", stack_versions: "" } }
      assert_nil project.reload.stack_versions, "blank goes back to following the default"

      user.update!(stack_versions: false)
      get edit_project_path(project)
      assert_select "select[name='project[stack_versions]'] option[value='']", text: "Use my default (Off)"
    end

    test "saving the type changes the page's panels" do
      user = sign_in
      project = user.projects.create!(name: "Desk Lamp")
      # A BOM LINE, so the panel would render if the type left it visible: an empty BOM is absent on
      # its own since slice 6, and the count of 0 below would pass over nothing.
      project.boms.create!(user:).lines.create!(user:, part_name: "M3 screw", quantity: 4, unit: "each")
      get project_path(project)
      assert_select "section.bom-panel", 1, "the visible arm, so the assertion below is a CHANGE"

      patch project_path(project), params: { project: { name: "Desk Lamp", kind: "laser" } }

      assert_equal "laser", project.reload.kind
      get project_path(project)
      assert_select "section.bom-panel", count: 0
    end

    # THE CHIPS ARE DERIVED FROM WHAT THE USER HAS, and `other` is dropped because it is the column
    # default — a chip for "everything nobody typed" filters nothing.
    test "the index filters by kind, with chips for the kinds this user actually has" do
      user = sign_in
      user.projects.create!(name: "Cut Box", kind: "laser")
      user.projects.create!(name: "Bracket", kind: "print")
      user.projects.create!(name: "Untyped")

      get projects_path
      assert_select ".projects-toolbar a.chip", text: "Laser cutting"
      assert_select ".projects-toolbar a.chip", text: "3D printing"
      assert_select ".projects-toolbar a.chip", text: "Other", count: 0

      get projects_path(kind: "laser")
      assert_select ".project-card .project-name", text: "Cut Box"
      assert_select ".project-card .project-name", text: "Bracket", count: 0
      assert_select ".projects-toolbar a.chip.active", text: "Laser cutting"
    end

    # A FILTER WITH NO SURVIVORS STILL OFFERS ITS WAY OUT (found in review): the type row used to
    # render only when the maker HAD typed projects, so a stale `?kind=` — a bookmark, Back after
    # retyping the last laser project — showed the empty state with no "All types" chip.
    test "a kind filter with no matching project still renders the chip that clears it" do
      user = sign_in
      user.projects.create!(name: "Untyped")

      get projects_path(kind: "laser")

      assert_response :success
      assert_select ".filter.chip", text: "All types"
    end

    test "an unknown kind filters nothing rather than emptying the page" do
      user = sign_in
      user.projects.create!(name: "Cut Box", kind: "laser")

      get projects_path(kind: "wormhole")

      assert_select ".project-card .project-name", text: "Cut Box"
    end

    # BADGE A NON-DEFAULT KIND ONLY (S4-6's own rule: a field you can set and never see is worse
    # than no field, and badging a default is noise).
    test "a card badges its kind, and an untyped project's card carries none" do
      user = sign_in
      user.projects.create!(name: "Cut Box", kind: "laser")
      user.projects.create!(name: "Untyped")

      get projects_path

      assert_select ".project-tile .badge.project-kind", 1
      assert_select ".project-tile .badge.project-kind", text: "Laser cutting"
    end
  end
end
