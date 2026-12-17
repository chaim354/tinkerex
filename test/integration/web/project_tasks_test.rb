require "test_helper"

module Web
  class ProjectTasksTest < ActionDispatch::IntegrationTest
    PASSWORD = "correct horse battery staple".freeze

    # The project detail view reads file metadata + capabilities through FileLayer.current; pin a
    # real backend so the share CI leg (no LIBRARY_PATH) doesn't fail on backend construction.
    setup do
    end

    def sign_in(email = "maker@example.com")
      user = User.find_by(email:) ||
             User.create!(email:, password: PASSWORD, confirmed_at: Time.current)
      sign_in_web!(user, password: PASSWORD)
    end

    test "add a task to a project" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      assert_difference "project.tasks.count", 1 do
        post project_tasks_path(project), params: { task: { title: "Print base" } }
      end
      task = project.tasks.last
      assert_equal "todo", task.status
      assert_redirected_to project_path(project)
    end

    # WITHOUT JAVASCRIPT A REFUSED FIRST TASK RETURNS WITH ITS PANEL OPEN (Projects::PanelReturn): the
    # project has no tasks, so the plain page would carry no To-dos panel to show the refusal beside.
    test "a refused task without JavaScript returns to the opened To-dos panel" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      assert_no_difference "project.tasks.count" do
        post project_tasks_path(project), params: { task: { title: "" } }
      end
      assert_redirected_to project_path(project, add: "tasks", anchor: "project-tasks")
      follow_redirect!
      assert_select "#project-tasks form.task-form"
    end

    # The two tests above/below POST `task: {...}` as a nested hash, which bypasses the form
    # entirely — it cannot see a malformed `name` attribute, so it stays green while the panel's
    # Add button is a hard 400. These two pin the WIRE FORMAT instead. Same shape as the PR #69
    # `scope:` gotcha, one view over.
    test "the add-task field is named for the key the controller requires" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      # ?add=tasks: an empty To-dos panel is absent until "+ Add panel" opens it (slice 6).
      get project_path(project, add: "tasks")
      assert_select "form.task-form input[type=text][name=?]", "task[title]"
    end

    test "submitting the add-task form as a browser does creates the task" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      get project_path(project, add: "tasks")

      # Scrape the form's OWN field name and submit that, urlencoded, so this test follows the
      # view rather than restating it — a name that stops matching the controller fails here.
      field = css_select("form.task-form input[type=text]").first
      assert field, "the add-task form should render a title field"

      assert_difference -> { project.tasks.count }, 1 do
        post project_tasks_path(project),
             params: "#{CGI.escape(field["name"])}=Print+base&commit=Add",
             headers: { "CONTENT_TYPE" => "application/x-www-form-urlencoded" }
      end
      assert_redirected_to project_path(project)
      assert_equal "Print base", project.tasks.last.title
    end

    test "open to-dos are listed and the done ones fold under a closed N done" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      project.tasks.create!(user:, title: "A", status: "todo")
      project.tasks.create!(user:, title: "B", status: "done")
      get project_path(project)
      assert_select "#project-tasks > .panel-head .task-count", text: "1 open"
      assert_select "#project-tasks > .task-list .task-row .task-title", text: "A"
      assert_select "#project-tasks > .task-list .task-title", text: "B", count: 0
      assert_select "#project-tasks > details.tasks-done:not([open]) > summary", text: "1 done"
      assert_select "#project-tasks > details.tasks-done .task-row.task-row--done .task-title", text: "B"
    end

    # A DOING TASK IS AN OPEN TO-DO. The web draws no third state, but the desktop client's board
    # still moves a task to `doing` through v1, and Task::STATUSES keeps it. Selecting the open list
    # with `todo?` would make that task vanish from the page with nothing going red anywhere else.
    test "a doing task is listed among the open to-dos, and its check button sends done" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      task = project.tasks.create!(user:, title: "Sand the base", status: "doing")
      get project_path(project)
      assert_select "#project-tasks > .panel-head .task-count", text: "1 open"
      row = css_select("#project-tasks > .task-list .task-row").find { |r| r.at_css(".task-title")&.text == "Sand the base" }
      assert row, "the doing task is not among the open to-dos"
      check = row.at_css("form[action='#{task_path(task)}'] button.task-check")
      assert check, "the doing task has no check button"
      assert_equal "Check off the to-do Sand the base", check["aria-label"]
      assert_equal "done", row.at_css("form[action='#{task_path(task)}'] input[name='task[status]']")["value"]
      assert_select "#project-tasks details.tasks-done", count: 0
    end

    test "a done to-do's check button sends todo, and pressing it says Reopened" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      task = project.tasks.create!(user:, title: "Wire the LED", status: "done", completed_at: Time.current)
      get project_path(project)
      row = css_select("#project-tasks > details.tasks-done .task-row").first
      assert row, "the done to-do is not under N done"
      check = row.at_css("button.task-check")
      assert_equal "Reopen the to-do Wire the LED", check["aria-label"]
      sent = row.at_css("form[action='#{task_path(task)}'] input[name='task[status]']")["value"]
      assert_equal "todo", sent

      patch task_path(task), params: { task: { status: sent } }, as: :turbo_stream
      assert_equal "todo", task.reload.status
      assert_includes response.body, "Reopened “Wire the LED”."
    end

    # THE ADD FIELD IS ALWAYS THERE: a checklist is typed into, so it is not a composer behind
    # "Add…". And it still names the key the controller requires (§14d's `scope:`).
    test "the add form is outside any details and its field is named task[title]" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      project.tasks.create!(user:, title: "A", status: "done")
      get project_path(project)
      form = css_select("#project-tasks form.task-form").first
      assert form, "the To-dos panel has no add form"
      assert_nil form.ancestors("details").first, "the add form is inside a details"
      field = form.at_css("input[type=text]")
      assert_equal "task[title]", field["name"]
      assert_equal "Add a to-do", field["aria-label"]
      assert_equal "Add a to-do", field["placeholder"]
      assert form.at_css("input[type=submit][value='Add']"), "the submit does not read Add"
    end

    test "change a task's status" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      task = project.tasks.create!(user:, title: "A", status: "todo")
      patch task_path(task), params: { task: { status: "done" } }
      assert_equal "done", task.reload.status
      assert task.completed_at.present?, "moving to done stamps completed_at"
    end

    test "delete a task" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      task = project.tasks.create!(user:, title: "A")
      assert_difference "project.tasks.count", -1 do
        delete task_path(task)
      end
    end

    test "a task not scoped to a project is 404 here, never a 500" do
      user = sign_in
      task = user.tasks.create!(title: "loose")   # taskable nil (optional) — not a project task
      patch task_path(task), params: { task: { status: "done" } }
      assert_response :not_found
    end

    test "moving a task out of done clears completed_at" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      task = project.tasks.create!(user:, title: "A", status: "done", completed_at: Time.current)
      patch task_path(task), params: { task: { status: "todo" } }
      assert_nil task.reload.completed_at
    end

    # --- a REFUSED update must change nothing, and must say so ---------------------
    #
    # Both status tests above send a VALID status, so the write always succeeded and neither could
    # ever see the defect below — §14e's "a green suite over something that never worked". `#update`
    # decided whether to null completed_at from the PARAMS and wrote it with `update_column`, which
    # skips validation, so a refused write persisted `status="done", completed_at=NULL`: a pair no
    # sanctioned path can produce.
    test "a refused status change leaves status and completed_at consistent" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      task = project.tasks.create!(user:, title: "A", status: "done", completed_at: Time.current)

      patch task_path(task), params: { task: { status: "bogus" } }

      task.reload
      assert_equal "done", task.status, "an invalid status must not be persisted"
      # A NIL/NON-NIL claim, deliberately — NOT "the stamp is unchanged" compared at `.to_i` (§15):
      # the request lands in the same whole second as the fixture, so that spelling would stay green
      # over exactly the write this pins.
      assert_not_nil task.completed_at, "a refused write must not null the stamp behind it"
    end

    # Silence was the other half: the action rendered the panel with no `alert:`, so the user pressed
    # a button, watched the panel redraw unchanged, and was told nothing — the same failure `create`
    # was already fixed for (the invalid-add test further down).
    test "a refused update reports itself inside the replaced panel" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      task = project.tasks.create!(user:, title: "A", status: "done", completed_at: Time.current)

      patch task_path(task), params: { task: { status: "bogus" } }, as: :turbo_stream

      assert_select "turbo-stream[target=project-tasks]"
      assert_match(/task-error/, response.body)
    end

    # THE DONE BRANCH WAS NON-ATOMIC: `complete!` committed first and the second write could then
    # fail, leaving a task marked done still carrying the title the user was replacing. One
    # validated write makes the refusal total.
    test "a done transition the model refuses leaves the task not done" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      task = project.tasks.create!(user:, title: "A", status: "todo")

      patch task_path(task), params: { task: { status: "done", title: "" } }

      task.reload
      assert_equal "todo", task.status, "a refused done transition must not half-commit"
      assert_nil task.completed_at
    end

    # --- Turbo Streams: adding a task must not repaint the whole page --------------

    # THE COMPLAINT: adding one row re-ran the ENTIRE show action — build log rich text, the Files
    # panel, every attachment thumbnail, the sheets — and repainted the page, losing the scroll
    # position. Now the response is one element.
    test "a turbo_stream add replaces only the tasks panel, and does not redirect" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")

      post project_tasks_path(project), params: { task: { title: "Print base" } }, as: :turbo_stream

      assert_response :success
      assert_equal "text/vnd.turbo-stream.html", response.media_type
      assert_select "turbo-stream[action=replace][target=project-tasks]", count: 1
      # In the panel's own list, not merely somewhere in the response: the notice toast names the
      # task too, so a body match stays green over a panel streamed with no tasks at all.
      assert_includes response.body.scan(%r{<span class="task-title">([^<]*)</span>}).flatten, "Print base"
      # The rest of the page is genuinely absent — not merely not asserted.
      assert_no_match(/attachments-panel/, response.body)
      assert_no_match(/build-log/, response.body)
    end

    # THE DRIFT THIS PINS IS SILENT IN BOTH DIRECTIONS: rename the partial's root id and the stream
    # matches no element — the request still succeeds, the response is still 200, and the list just
    # stops updating with nothing in any log. Read from the response itself rather than from a
    # literal, so the two halves cannot be "fixed" apart.
    test "the stream target is the id the tasks partial actually renders" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")

      post project_tasks_path(project), params: { task: { title: "Print base" } }, as: :turbo_stream

      target = css_select("turbo-stream").first["target"]
      rendered_id = Nokogiri::HTML5.fragment(css_select("turbo-stream template").first.inner_html)
                                   .at_css("section")["id"]
      assert_equal target, rendered_id,
                   "the stream replaces ##{target} but the partial renders ##{rendered_id}"
    end

    test "status changes and deletes stream too, rather than reloading" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      task = project.tasks.create!(user:, title: "Print base", status: "todo", position: 0)

      patch task_path(task), params: { task: { status: "done" } }, as: :turbo_stream
      assert_select "turbo-stream[action=replace][target=project-tasks]", count: 1
      assert_equal "done", task.reload.status

      delete task_path(task), as: :turbo_stream
      assert_select "turbo-stream[action=replace][target=project-tasks]", count: 1
      assert_equal 0, project.tasks.count
    end

    # A turbo_stream response replaces the panel and NOTHING ELSE, so `redirect_to ... alert:` would
    # set a flash no response ever draws: the user submits an invalid task, watches the panel redraw
    # unchanged, and is told nothing. The error renders inside the replaced element.
    test "an invalid task reports itself inside the replaced panel, not into a flash nobody draws" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")

      assert_no_difference "project.tasks.count" do
        post project_tasks_path(project), params: { task: { title: "" } }, as: :turbo_stream
      end
      assert_select "turbo-stream[target=project-tasks]"
      assert_match(/task-error/, response.body)
    end

    # THE NO-JS PATH IS NOT A COURTESY — everything the panel renders is plain form markup, so the
    # feature works with Turbo absent. An ordinary HTML post still redirects, exactly as before.
    test "without turbo_stream the redirect is unchanged" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")

      post project_tasks_path(project), params: { task: { title: "Print base" } }
      assert_redirected_to project_path(project)
      assert_equal "Added the to-do “Print base”.", flash[:notice]
    end

    # --- what the panel says after a write (2026-11-02, the UX audit's B7) ---------------------

    # "Task added." was set and then dropped under Turbo: the stream replaced the panel and nothing
    # drew a flash. The stream now re-renders the layout's own flash stack beside the panel, so the
    # notice is a toast like any page's — and a check-off or a delete says what it did too.
    test "a turbo_stream add, check-off or delete draws its notice as a toast" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")

      post project_tasks_path(project), params: { task: { title: "Print base" } }, as: :turbo_stream
      assert_select "turbo-stream[action=replace][targets=?]", ".flash-stack", 1
      assert_select "turbo-stream[targets='.flash-stack'] template", html: /flash-notice/
      assert_includes response.body, "Added the to-do “Print base”."

      task = project.tasks.find_by!(title: "Print base")
      patch task_path(task), params: { task: { status: "done" } }, as: :turbo_stream
      assert_includes response.body, "Checked off “Print base”."

      delete task_path(task), as: :turbo_stream
      assert_includes response.body, "Deleted the to-do “Print base”."
    end

    # A REFUSAL DRAWS NO TOAST AND LOSES NOTHING: the error sits inside the add form, beside the field
    # still named for the key the controller requires (§14d). After an add the field is there again,
    # empty, for the next to-do.
    test "a refused add comes back inside the add form, and an add leaves the field empty for the next" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")

      post project_tasks_path(project), params: { task: { title: "" } }, as: :turbo_stream
      panel = Nokogiri::HTML5.fragment(css_select("turbo-stream[target=project-tasks] template").first.inner_html)
      assert panel.at_css("form.task-form .task-error[role=alert]"), "the error is not inside the add form"
      assert panel.at_css("form.task-form input[name='task[title]']")
      assert_select "turbo-stream[targets='.flash-stack']", 0

      post project_tasks_path(project), params: { task: { title: "Print base" } }, as: :turbo_stream
      panel = Nokogiri::HTML5.fragment(css_select("turbo-stream[target=project-tasks] template").first.inner_html)
      assert panel.at_css("form.task-form input[name='task[title]']"), "the add field left after an add"
      assert_nil panel.at_css("input[name='task[title]']")["value"], "the last title was left in the field"
    end

    # THE DELETE CONFIRM NAMES THE TO-DO (§H: "Delete task?" was the one confirm that named nothing),
    # and the control is the page's one destructive shape.
    test "a to-do's delete is a named, confirmed linkbtn danger" do
      user = sign_in
      project = user.projects.create!(name: "Lamp")
      task = project.tasks.create!(user:, title: "Wire the LED", status: "todo", position: 0)

      get project_path(project)

      assert_select "form[action=?][data-turbo-confirm=?] button.linkbtn.danger.small.task-delete",
                    task_path(task), "Delete the to-do “Wire the LED”?", text: "Delete"
    end
  end
end
