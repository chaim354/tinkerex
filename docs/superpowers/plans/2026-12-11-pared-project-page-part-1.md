# The project page, pared down, part 1: implementation plan

> **For agentic workers:** execute with `.claude/commands/execute-plan.md` (CLAUDE.md §15), which
> overrides any generic subagent loop. Tasks run **in order, one at a time**: they share files.
> One implementer owns a task end to end. The orchestrator commits; an implementer never does.

**Goal:** Ship changes 7, 6, 5, 2 and 3 of the pared-down project page as one PR with one commit
per change, plus a mechanical rename.

**Architecture:** Changes 7, 6 and 5 change the web pages and the MCP tools only; no column leaves
and the v1 API is untouched, because the installed desktop client depends on both. Changes 2 and 3
delete a feature each and carry one migration each, and every migration keeps existing pages as
they are.

**Tech stack:** Rails 8, Hotwire (Turbo, Stimulus), Minitest, SQLite in dev and test.

**Spec:** `docs/superpowers/specs/2026-12-11-pared-project-page-part-1-design.md`. Read it first.

---

## Rules for every task

**Read before you touch.** CLAUDE.md §14d, §14e and §15. Then the invariant file for the paths
you edit:

- any template, class name or stylesheet: `docs/invariants/design-system.md`;
- `app/models/previews/`, file pages, embeds, the sandbox: `docs/invariants/files-preview.md`;
- `Project::Discovery`, adoption, intake: `docs/invariants/project-intake.md`.

**Line numbers in this plan are from the branch's start** (`2a4e127a`). Earlier tasks move them.
Find each site by its symbol or text.

**Never run** `git commit`, `git checkout`, `git restore`, `git stash`, `git reset` or
`git clean`. Earlier tasks may be uncommitted in the same files, and those commands destroy them.

**Mutation-check every guard you add** (CLAUDE.md §15), this way:

1. Copy the file you will break to the scratch directory named in your brief.
2. Break the production code the new assertion guards. Run the test. It must go **red**. Keep the
   failure output for your report.
3. Copy the snapshot back. Run `diff` against it to confirm. Delete `tmp/cache/bootsnap*`.
4. Run the test again. It must be green.

**Running tests.** A bare `bin/rails test` errors without a library path:

```bash
LIBRARY_PATH=$(mktemp -d) LIBRARY_BACKEND=share bin/rails test test/path/one_test.rb
```

Before you report, run these three, one at a time, and report each result line:

```bash
bin/ci test
```

```bash
bin/ci system
```

```bash
bin/ci style
```

**Shell.** The shell is zsh: quote every glob, and do not rely on `$VAR` word-splitting. Run
repo-editing Ruby as `LANG=en_US.UTF-8 ruby -Eutf-8:utf-8`.

**Templates.** Never write a closing ERB tag inside an ERB comment (CLAUDE.md §14d). The strings
in this plan use the curly quotes the app already uses: “ and ”.

**Sweep the prose.** When you change a behaviour, grep for every comment, doc and test name that
describes the old one and fix them in the same task. Do not leave a comment describing code that
is gone.

**Do not touch** anything under `app/controllers/v1/`, `test/integration/v1/`, or the tool
classes in `app/mcp/mcp_server/tools/tasks.rb` and `build_log.rb`. Those tests must pass unedited.

**Report back:** every file changed, created and deleted; tests added and removed; each mutation
with its actual red output; the three result lines; anything the plan got wrong or missed.

---

## Task 1: To-dos and Log (change 7)

**Commit message:** `Tasks are To-dos and the Build log is the Log, on the web`

**Behaviour**

- [ ] `app/models/project.rb`, `PANEL_LABELS`: `"build_log" => "Log"`, `"tasks" => "To-dos"`.
- [ ] `app/views/projects/_tasks.html.erb` becomes a checklist. Keep `id="project-tasks"` (the
  Turbo target), `layout = @project.panel_layout`, `panel_title`, `panel_intro`, the
  `scope: :task` form and the `@task_error` paragraph. The new shape:
  - head: the title, then `N open` (omitted when there are no tasks at all);
  - every task that is **not done**, in the order given, each rendered with `projects/task`.
    A `doing` task is in this list;
  - the add form, always visible, no `<details>`: one text field with placeholder and
    `aria-label` "Add a to-do", keeping `value: @task_draft` and the `task-title-<id>` id, and a
    submit reading "Add";
  - a closed `<details>` whose summary is `N done`, holding the done tasks. Omitted when none.
  - `panel--quiet` when there are no tasks, as today.
- [ ] `app/views/projects/_task.html.erb`: a row is a check button, the title, and Delete.
  - The check button is a `button_to` PATCH to `task_path(task)` sending `task[status]`: `done`
    for an open task, `todo` for a done one. `aria-label` "Check off the to-do TITLE" or "Reopen
    the to-do TITLE". `aria-pressed` true on a done task.
  - Delete keeps `linkbtn danger small task-delete`. Its `aria-label` is "Delete the to-do
    TITLE" and its confirm "Delete the to-do “TITLE”?".
  - No status groups, no `task-state` marker, no Todo / Doing / Done buttons.
- [ ] `app/assets/stylesheets/pages/projects.css`: remove `.tasks-group`, `.task-state*`,
  `.task-move`, `.status-done .task-title`. Add the check button (a 16px box, `--radius-control`,
  `--line-strong` border; filled `--fg` with a tick when done) and the struck-through, muted title
  of a done row. Follow `design-system.md`: layered rules, tokens only, no new component selector
  outside `components.css`. Remove `components.css`'s `.tasks-group h3` rule.
- [ ] `app/controllers/projects/tasks_controller.rb`:
  - create: `"Added the to-do “#{task.title}”."`;
  - update with a status: `"Checked off “#{task.title}”."` when the task is now done, otherwise
    `"Reopened “#{task.title}”."`; without a status: `"Saved the to-do “#{task.title}”."`;
  - destroy: `"Deleted the to-do “#{title}”."`;
  - drop `composer_open:` and `@task_composer_open`; rewrite the class comment.
- [ ] Log: `_build_log.html.erb` `aria-label="Add a log entry"`. "Add entry", "What did you do?",
  "Delete entry", "Added the log entry." stay.
  `app/controllers/projects/build_log_entries_controller.rb` permits `:body` only.
- [ ] README:
  - `app/models/readme.rb` `template_for`: last heading `## Log`;
  - `app/views/projects/_readme_editor.html.erb`: insert buttons "To-dos" and "Log";
  - `app/models/readme/live/task_list.rb`: no `*(doing)*` suffix; empty text "No to-dos yet.";
  - `app/models/readme/live/log_table.rb`: no `**Milestone:**` prefix; empty text "No log
    entries yet.".
- [ ] `app/models/project/publication/feed.rb`: item title `"Log — #{date}"`.
- [ ] `app/helpers/projects_helper.rb` `HIDDEN_ROW_NOUNS`: `"tasks" => "to-do"`,
  `"build_log" => "log entry"`.
- [ ] `app/views/projects/show.html.erb` stats line: "to-do(s) done", "log entry/entries".
- [ ] `app/views/help/show.html.erb` and `app/views/settings/users/edit.html.erb`: "to-dos" for
  "tasks", "its log" for "its build log".
- [ ] `docs/invariants/design-system.md`: where it names the Build log and Tasks panels by label.

**Unchanged on purpose:** the keys `tasks` and `build_log`, the README directives, DOM ids,
routes, models, `Task::STATUSES`, `BuildLogEntry::ENTRY_TYPES`, v1, and the MCP task and
build-log tools.

**Tests**

- [ ] Rewrite the assertions that pin the old labels and structure. Known sites:
  `test/models/readme/live_test.rb` (:261, :262, :271-281, :293),
  `test/integration/web/project_tasks_test.rb` (:79-80, :242, :257, :261, :264, :296),
  `test/integration/web/notice_grammar_test.rb:64`,
  `test/integration/web/project_page_test.rb` (:56-57, :202-206, :346-407, :473),
  `test/integration/web/project_hub_audit_test.rb` (:72-77),
  `test/integration/web/public_feed_test.rb` (:64, :120, :137-138, :266),
  `test/integration/web/readme_edit_test.rb:83`, `test/models/readme_test.rb:233`,
  `test/models/project/layout_document_test.rb:491`, `test/models/project/kind_test.rb:495`,
  `test/system/readme_editor_test.rb:77`, `test/system/page_editor_test.rb` (:40-45),
  `test/system/projects_models_pages_test.rb` (:68-78).
- [ ] New, in `project_tasks_test.rb`, each mutation-checked:
  - a task whose status is `doing` renders among the open to-dos, with a check button that sends
    `done` (mutation: select open tasks with `todo?` only);
  - the check button on a done task sends `todo`, and the response flashes "Reopened “…”.";
  - the add form is outside any `<details>` and its field is named `task[title]`.
- [ ] New, in `readme/live_test.rb`: a `doing` task renders `- [ ]` with no suffix, and a
  milestone entry renders without the prefix.

---

## Task 2: Status is Archive (change 6)

**Commit message:** `A project is archived or it is not: the web and MCP stop speaking of status`

**Behaviour**

- [ ] `app/views/projects/show.html.erb` head: remove the "Project" eyebrow, the status badge
  (active / paused / done), the visibility badge, and the whole `.project-stats` line. **Keep**
  the "Archived" badge and the "Public page" link (the link is inside the `published?` block;
  keep the block, drop the badge). Remove the eyebrow and stats rules from
  `pages/projects.css`. The "Also in this project" line stays until task 5: make sure it still
  renders correctly with no stats line before it (its rule uses `:has(+ .project-also)`).
- [ ] `app/views/projects/_form.html.erb`: remove the Status select.
- [ ] `app/controllers/projects_controller.rb`: `project_params` no longer permits `:status`
  (remove the code that drops `"archived"` with it). Remove `"status"` from `SORTS`.
- [ ] `app/helpers/projects_helper.rb`: remove `projects_in_order`'s status ordering (delete the
  helper if nothing else uses it) and the Status chip in `projects/index.html.erb`.
- [ ] `app/views/projects/_card.html.erb`: no status badge. The "New" badge shows when
  `discovered_at.present? && opened_at.nil?`, with class `badge project-new`. The Unarchive
  button stays. Rewrite the comment above it.
- [ ] `app/controllers/home_controller.rb`: Recent lists every project that is not archived.
  `home/index.html.erb`: the heading reads "Projects".
- [ ] `app/views/public/projects/_page.html.erb`: no status badge in the byline.
- [ ] `app/assets/stylesheets/components.css`: remove the `.status-active/paused/done/planning`
  rules that nothing uses now; keep what the Archived badge and the To-dos panel need.
- [ ] The model is untouched: the column, the enum, `archive!`, `unarchive!`, `archived_at`.

**MCP** (`app/mcp/mcp_server/tools/projects.rb`, `render.rb`, `app/mcp/mcp_server.rb`)

- [ ] `Render.project` returns
  `{ slug:, name:, archived: p.archived?, archived_at: time(p.archived_at), kind:, visibility:, folder:, open_tasks:, updated_at: }.compact`.
  No `status`. Remove the separate `archived_at` merges in `GetProject` and `UpdateProject`.
- [ ] `ListProjects`: the `status` property is replaced by
  `archived: { type: "boolean", description: "true lists archived projects only, false leaves them out. Omitted, both are listed." }`.
  `perform(user, archived: nil, q: nil)`: no filter when nil, `scope.archived` when true,
  `scope.where.not(status: "archived")` when false. Description: "List this user's projects,
  newest change first: slug, name, whether it is archived, kind, library folder path, open task
  count. Filter with archived (true or false) and/or a name substring. …" (keep the cap sentence).
- [ ] `CreateProject`: no `status` property or argument.
- [ ] `UpdateProject`: `archived: { type: "boolean" }` in place of `status`. After the field
  update: `p.archive!` when `archived == true` and it is not archived; `p.unarchive!` when
  `archived == false` and it is. Description: "Change a project's name, description or kind;
  only the fields given change. archived true archives it (stamping archived_at) and false
  unarchives it. There is no delete."
- [ ] `GetProject` description: "whether it is archived" for "status".
- [ ] `INSTRUCTIONS` last sentence: `there is no delete tool, archive a project with
  update_project archived true.` Module comment: archiving, not "a status".
- [ ] `docs/guides/mcp.md`: the same changes.

**Docs:** `docs/invariants/project-intake.md` (the New badge rule, without `planning`),
`docs/invariants/design-system.md` (the stats line).

**Tests**

- [ ] Rewrite: `test/integration/mcp/projects_tools_test.rb` (:44-57, :94-106) and any MCP test
  reading `status` from a project; `test/integration/web/projects_flow_test.rb` (:61-92 badges,
  :224-230 status update, the Status sort); `test/integration/web/project_page_test.rb` (:81,
  :91-107, the `project-stats` lines); `project_attachments_test.rb` and
  `project_hub_audit_test.rb` (`project-stats`); `test/integration/web/home_test.rb` (:118-121:
  a done project is now listed); `test/integration/web/public_project_test.rb` (:96-102).
- [ ] New, each mutation-checked:
  - `PATCH /projects/:slug` with `project[status]=done` leaves the status unchanged (mutation:
    permit `:status` again);
  - the project page of an archived project shows "Archived", and a non-archived one renders no
    `.badge` in its head;
  - MCP `update_project` with `archived: true` then `false` archives and unarchives, and the
    result carries `archived` and no `status` key;
  - MCP `list_projects` with `archived: false` leaves an archived project out.
- [ ] `test/integration/v1/projects_test.rb` passes unedited.

---

## Task 3: The README is the description (change 5)

**Commit message:** `The README is the description: the field leaves the web and MCP`

**Behaviour**

- [ ] Stop showing it: the `.project-description` paragraph in `projects/show.html.erb` and its
  rule in `pages/projects.css`; the paragraph in `public/projects/_page.html.erb`; the blurb in
  `public/_project_card.html.erb`; the sub-line in `shared/_result_group.html.erb`.
- [ ] Stop editing it: the textarea in `projects/_form.html.erb`; the field in
  `welcome/projects/new.html.erb`; `:description` in `ProjectsController#project_params` and in
  `Welcome::ProjectsController`; the description textarea and `data-description` in
  `projects/_page_intro.html.erb` (the cover picker stays; reword the card if it now only picks a
  cover); the `description` handling in `layout_editor_controller.js` (about :158-160, :517-521,
  :656-659); `attrs[:description]` in `Projects::PanelsController`.
- [ ] `app/controllers/search_controller.rb`: projects match on name only. Fix the comment.
- [ ] Layout text. `Project::LayoutDocument::PAGE_KEYS` becomes `%w[cover]`. Add
  `RETIRED_PAGE_KEYS = { "description" => "The description is the README now; that key was skipped." }`.
  In `layout_document/merge.rb`, where unknown page keys are rejected (`unknown = raw.keys -
  PAGE_KEYS`), drop retired keys first and add each one's note once, the way `retired` does for
  `RETIRED_PANELS`. `export.rb` no longer writes it; `save.rb` no longer returns it;
  `Project::Page#layout_document` no longer passes it.
- [ ] **Kept:** the column; v1; `Readme.template_for`, which still starts from
  `project.description`. Say so in a comment there: it is the one web reader left.
- [ ] MCP: remove `description` from `CreateProject` and `UpdateProject` (property, argument,
  `.merge`) and from `GetProject` (its `.merge` and its description text). `docs/guides/mcp.md`
  follows.
- [ ] Docs: nothing in `docs/invariants` states a rule about the field; fix any comment that
  calls it shown or editable.

**Tests**

- [ ] Rewrite or remove: `test/integration/web/project_blocks_test.rb` and
  `test/system/page_blocks_test.rb` (the page-intro description parts only; the files go in
  task 4), `test/models/project/layout_document_test.rb` (`page.description`),
  `test/integration/web/projects_flow_test.rb` (:189-196, :515),
  `test/integration/web/search_test.rb` (:26-43), `test/models/project/page_test.rb`,
  `test/integration/web/welcome_test.rb` (:110, :125),
  `test/integration/mcp/projects_tools_test.rb` (:18-22, :69-82, :95-98).
- [ ] `test/models/readme_test.rb` (:224-228, the template uses the description) passes unedited.
- [ ] New, each mutation-checked:
  - a project with a stored description renders no `.project-description` on the maker's page
    and its text is absent from the public page and public card;
  - `PATCH /projects/:slug` with `project[description]=x` leaves the column unchanged;
  - layout text with `page: { description: "x" }` applies, returns the retired note, and leaves
    the stored description unchanged (mutation: treat it as an unknown key);
  - search for a word that is only in a description finds nothing.
- [ ] `test/integration/v1/projects_test.rb` passes unedited (it creates with a description).

---

## Task 4: Content blocks go (change 2)

**Commit message:** `Content blocks go: text and links live in the README`

**Delete outright**

- [ ] `app/models/project_block.rb`; `has_many :blocks` in `project.rb`; `has_many
  :project_blocks` in `user.rb`.
- [ ] `app/views/projects/_block_editor.html.erb`, `_block_panel.html.erb`,
  `app/views/public/projects/_block_panel.html.erb`.
- [ ] `app/controllers/projects/block_previews_controller.rb` and its route.
- [ ] The embed stack: `app/controllers/files/embeds_controller.rb`,
  `app/controllers/public/files/embeds_controller.rb`, both routes,
  `app/views/files/embeds/`, `app/views/public/files/embeds/`, `app/views/files/embed_gone.html.erb`,
  `app/views/layouts/embed.html.erb`, `app/views/shared/_file_embed.html.erb`,
  `ProjectsHelper#file_block_frame_url`, `Project::Publication::Links#embed_url_for`. Before
  deleting each, grep for another caller; if one exists, stop and report it. The HTML sandbox
  (`SandboxController`, `HtmlSandbox`) stays.
- [ ] `Project::FolderListing#folder_file_paths` and `Project::Hub#folder_files`.
- [ ] Tests: `test/models/project_block_test.rb`, `test/integration/web/project_blocks_test.rb`,
  `test/system/page_blocks_test.rb`, `test/integration/web/file_embed_test.rb`,
  `test/system/embedded_files_test.rb`.

**Edit**

- [ ] `app/models/project/kind.rb`: `BLOCK_PREFIX`, `BLOCK_DEFAULT_WIDTHS`, `Layout#block_kinds`,
  `#block?`, `#block_kind`, `block_key`, the `block_kind:` parameters of `width_for` and
  `default_width`, and in `layout_for` the `blocks:` parameter, the block keys in the vocabulary,
  the "unnamed block lands first" step and `block_kinds:`.
- [ ] `Project#panel_layout` / `#visible_panels` (`blocks:`), `Project::Page#layout_document`.
- [ ] `Project::Hub`: `blocks`, `blocks_by_key`, the block labels in `panel_labels`, the block
  ids in `page_nodes` and `page_thumbs`, the layout pairs.
- [ ] `Project::Publication`: `layout(blocks:)`, `blocks`, `blocks_by_key`, `block_image_node`,
  `block_file_node`, and the block ids in `page_nodes` and the thumbs.
- [ ] `Project::LayoutDocument` (`layout_document.rb`, `merge.rb`, `save.rb`, `export.rb`):
  every block arm, `BLOCK_COMMON`, `BLOCK_FIELDS`, the outside notes, `blocks_from`, the
  `ProjectBlock::CAP` check. **Pasted layout text naming `- block:` is skipped with one note**
  ("Content blocks were removed; that entry was skipped."), the way `RETIRED_PANELS` is, and is
  never an error.
- [ ] `Projects::PanelsController`: `write_blocks`, `held_by_browser`'s block handling.
  `Projects::LayoutScoped`: the blocks memo, layout pairs, `files:`.
- [ ] Views: the block branch of `_panel_body.html.erb`; the block `data-*` in
  `_panel_slot.html.erb`; the `blockish` Delete control in `_panel_strip.html.erb`; the "Add
  block" menu and cap message in `_layout_bar.html.erb`; `block-cap` / `block-kinds` values and
  the `block_templates` render in `show.html.erb`; the block branch and prose in
  `public/projects/_page.html.erb`.
- [ ] `layout_editor_controller.js`: `addBlock`, `deleteBlock`, block field editing, the link
  card, `previewMarkdown`, `adoptBlock`, the block arms of `entry()` and `slotProblem`, the
  `blockCap` / `blockKinds` values and the `preview` / `linkCard` targets.
- [ ] CSS: the block rules in `components.css`, `pages/projects.css`, `pages/preview.css`,
  `shell.css`. `test/css_hygiene_test.rb:40` names one of them.
- [ ] `lib/schema_map.rb`: the table and its two edges.

**Tabs must keep working.** The tab's `<template>` lives in
`app/views/projects/_block_templates.html.erb` under the target `blockTemplate`, and tabs share
`mintSlot` and the `new-N` counter with blocks.

- [ ] Create `app/views/projects/_tab_template.html.erb` holding only the tab template, with
  `data-layout-editor-target="tabTemplate"`. Delete `_block_templates.html.erb`. Render the new
  partial where the old one was rendered.
- [ ] In the JS, rename the target to `tabTemplate`; `mintSlot` serves tabs only. "An entry with
  a kind is not a panel" still holds for `kind: "tab"` in `save.rb`, `panels_controller.rb` and
  the JS. `test/integration/web/project_tabs_test.rb:155` asserts the old target name.
- [ ] Run `test/system/page_tabs_test.rb` and `test/integration/web/project_tabs_test.rb` before
  and after; add a tab in the editor in the system test if none does.

**Migration:** `db/migrate/20261215120000_drop_project_blocks.rb`

```ruby
# frozen_string_literal: true

# Content blocks are gone (spec 2026-12-11). Three steps, in this order:
#   1. A project's text and link blocks are copied into one Log entry, because that text exists
#      nowhere else. Image and file blocks are not: the file each showed is still in the folder.
#   2. `block:` keys leave every stored layout.
#   3. The table is dropped.
# `down` rebuilds the empty table so the schema can be walked back. The rows are not restored.
class DropProjectBlocks < ActiveRecord::Migration[8.1]
  class Block < ActiveRecord::Base
    self.table_name = "project_blocks"
    self.inheritance_column = nil
  end

  class Project < ActiveRecord::Base
    self.table_name = "projects"
    self.inheritance_column = nil
  end

  class Entry < ActiveRecord::Base
    self.table_name = "build_log_entries"
    self.inheritance_column = nil
  end

  class RichText < ActiveRecord::Base
    self.table_name = "action_text_rich_texts"
    self.inheritance_column = nil
  end

  RESCUED = %w[text link].freeze
  LEAD = "Content blocks were removed from project pages. This is what this page's text and " \
         "link blocks held."
  KEY_PREFIX = "block:"

  def up
    rescue_written_text
    strip_block_keys
    drop_table :project_blocks
  end

  def down
    create_table :project_blocks do |t|
      t.text :body
      t.string :caption
      t.string :heading
      t.string :key, null: false
      t.string :kind, null: false
      t.string :line
      t.string :node_id
      t.integer :project_id, null: false
      t.string :url
      t.integer :user_id, null: false
      t.timestamps
      t.index [ :project_id, :key ], unique: true
      t.index [ :user_id, :project_id ]
    end
    add_foreign_key :project_blocks, :users
  end

  # The lines one project's blocks become, as plain text.
  def self.lines_for(blocks)
    blocks.flat_map do |b|
      if b.kind == "link"
        [ [ b.heading, b.url ].compact_blank.join(": "), b.line ]
      else
        [ b.heading, b.body ]
      end
    end.compact_blank
  end

  def self.html_for(lines)
    parts = ([ LEAD ] + lines).map { |l| ERB::Util.html_escape(l).gsub(/\r?\n/, "<br>") }
    "<div>#{parts.join("<br><br>")}</div>"
  end

  private

  def rescue_written_text
    Block.where(kind: RESCUED).order(:project_id, :id).group_by(&:project_id).each do |project_id, blocks|
      lines = self.class.lines_for(blocks)
      next if lines.empty?

      now = Time.current
      entry = Entry.create!(project_id:, user_id: blocks.first.user_id, entry_type: "note",
                            logged_at: now, created_at: now, updated_at: now)
      RichText.create!(record_type: "BuildLogEntry", record_id: entry.id, name: "body",
                       body: self.class.html_for(lines), created_at: now, updated_at: now)
    end
  end

  def strip_block_keys
    Project.where.not(panels: nil).find_each do |project|
      panels = project.panels
      next unless panels.is_a?(Hash)

      cleaned = panels.to_h do |name, value|
        case value
        when Array then [ name, value.reject { |k| k.to_s.start_with?(KEY_PREFIX) } ]
        when Hash then [ name, value.reject { |k, _| k.to_s.start_with?(KEY_PREFIX) } ]
        else [ name, value ]
        end
      end
      project.update_columns(panels: cleaned) unless cleaned == panels
    end
  end
end
```

- [ ] Write it, then run `bin/rails db:migrate` so `db/schema.rb` is regenerated. Check the diff
  of `db/schema.rb` holds **only** the dropped table and its foreign key (memory: Rails 8.1.4
  re-dumps columns in physical order; if unrelated tables move, restore those hunks by hand).
- [ ] Confirm how the app stores a build log body: create an entry in a console or test and read
  its `action_text_rich_texts` row (`record_type`, `name`, the HTML shape). Adjust `RichText`
  creation to match, and make the test read the rescued entry **through the real model**
  (`BuildLogEntry.find(...).body.to_plain_text`).

**Migration test:** `test/models/drop_project_blocks_migration_test.rb`, modelled on
`test/models/drop_maker_prefix_migration_test.rb` (drive `.new.up` / `.new.down` directly; the
test database is already past the migration, so each test first calls `down`).

- [ ] A project with a text block (heading and body), a link block (title, URL, line) and a file
  block gets exactly one new Log entry whose plain text holds the lead line, the heading, the
  body, the title and the URL. Mutation: skip `rescue_written_text`.
- [ ] A project with only image and file blocks gets no entry.
- [ ] `panels` of `{"order" => ["block:abc", "readme"], "hidden" => ["block:abc"], "widths" =>
  {"block:abc" => "half", "readme" => "full"}}` becomes the same without the three block keys,
  and `updated_at` does not move. Mutation: skip `strip_block_keys`.
- [ ] After `up` the table is gone; after `down` it is back and empty.
- [ ] HTML in a block body is escaped in the entry (`<script>` arrives as text).

**Derived guards to edit, not loosen:** `test/models/tenant_cleanup_test.rb` (:136-137, :170),
`test/models/structural_orphan_test.rb` (:74-78), `test/architecture_invariants_test.rb:1453`
(`ENUM_ATTRIBUTES`), `test/models/library/reset_test.rb`, `test/schema_map_test.rb`,
`test/rest_actions_test.rb`, `test/stimulus_hygiene_test.rb`, `test/css_hygiene_test.rb`,
`test/integration/web/template_hygiene_test.rb` (:302-318, :585-588, :722-723). Also the block
parts of `layout_document_test.rb` (about :278-480), `public_project_test.rb`, `kind_test.rb`
(:542-590), `page_tabs_test.rb`, `page_query_budget_test.rb` (:449-471), `publication_test.rb`
(:306-326), `project_hub_audit_test.rb` (:137-146), `thumb_spinner_test.rb`, `page_test.rb`.

- [ ] New, mutation-checked, in `layout_document_test.rb`: layout text holding a `- block: text`
  entry between two panels applies, returns the note once, and keeps both panels in order.

**Docs:** `CLAUDE.md` §5 (drop `project_blocks` from the table list; run
`test/docs_hygiene_test.rb`), `docs/invariants/files-preview.md` (the File block section, about
:763-785, and the mentions near :562 and :975).

---

## Task 5: Project kinds go (change 3)

**Commit message:** `Project kinds go: one default layout, and every page stays as it was`

**Migration:** `db/migrate/20261215130000_drop_project_kind.rb`

```ruby
# frozen_string_literal: true

# Project kinds are gone (spec 2026-12-11). A kind's preset hid panels on any project whose stored
# layout had no `hidden` key, on the maker's page and on the public page, feed, bundle and BOM CSV
# alike. Dropping the column alone would show those panels to visitors. So the preset is written
# into each such project's own layout first, and only then does the column go.
#
# HIDDEN and ELECTRONICS_ORDER are Project::Kind::PRESETS and Project::PANELS as they stood on
# 2026-12-15, copied here on purpose: a migration must not read a constant that later code changes.
# `down` restores the column with its default. The kinds themselves are not restored.
class DropProjectKind < ActiveRecord::Migration[8.1]
  class Project < ActiveRecord::Base
    self.table_name = "projects"
    self.inheritance_column = nil
  end

  HIDDEN = {
    "laser" => %w[bom wiring releases sheets],
    "print" => %w[wiring releases sheets],
    "cnc" => %w[bom wiring releases],
    "electronics" => %w[sheets]
  }.freeze
  ELECTRONICS_ORDER = %w[readme attachments photos schematics wiring models build_log tasks bom
                         releases sheets calculations].freeze

  def up
    Project.where(kind: HIDDEN.keys).find_each do |project|
      panels = project.panels.is_a?(Hash) ? project.panels.dup : {}
      panels["hidden"] = HIDDEN.fetch(project.kind) unless panels.key?("hidden")
      panels["order"] = ELECTRONICS_ORDER if project.kind == "electronics" && !panels.key?("order")
      project.update_columns(panels:) unless panels == project.panels
    end
    remove_column :projects, :kind
  end

  def down
    add_column :projects, :kind, :string, default: "other", null: false
  end
end
```

- [ ] Before writing it, check `HIDDEN` and `ELECTRONICS_ORDER` against
  `Project::Kind::PRESETS`, `LEAD` and `Project::PANELS` in the code as it stands. If they
  differ, the code wins: fix the constants and say so in your report.
- [ ] `bin/rails db:migrate`; the `db/schema.rb` diff holds only the removed column.

**Migration test:** `test/models/drop_project_kind_migration_test.rb` (each test calls `down`
first, then sets `kind` with `update_columns` through the migration's own `Project` class).

- [ ] laser, `panels` NULL: `hidden` is the laser set. Mutation: skip the `hidden` line.
- [ ] print, `panels` `{"views" => {"attachments" => "list"}}`: gains `hidden`, keeps `views`.
- [ ] laser, `panels` `{"hidden" => []}`: unchanged (the maker un-hid everything).
- [ ] electronics, `panels` NULL: `hidden` is `["sheets"]` and `order` starts
  `readme, attachments, photos, schematics, wiring`.
- [ ] mixed and other: `panels` untouched, `updated_at` untouched.
- [ ] **The page-level check.** After `up`, load the laser project through the real model:
  `project.panel_layout.hidden?("bom")` is true, and `Project::Publication` for it does not show
  the BOM (use the method the public BOM controller asks, `panel_visible?` or its current name).
  Mutation: skip the `hidden` line; both must go red.

**Delete**

- [ ] `app/models/project/hidden_rows.rb`; `Project::Page#hidden_rows` and `#kind_label`;
  `Project::Hub#hidden_rows`; `HIDDEN_ROW_NOUNS`, `hidden_row_label`, `hidden_row_path` in
  `projects_helper.rb`; the "Also in this project" block in `show.html.erb`; `.project-also` in
  `pages/projects.css`; its sentence in `docs/invariants/design-system.md` rule 14; its entry in
  `test/model_methods_test.rb`.
- [ ] In `app/models/project/kind.rb`: `DEFAULT`, `LABELS`, `PRESETS`, `HERO_ROLES`,
  `DEFAULT_HERO_ROLES`, `FAMILIES`, `KICAD_EXTS`, `REPO_WEIGHT`, `MIXED_SHARE`, `suggest`,
  `suggest_for`, `label`, `hero_roles`, `preset_hidden`, and the prose about presets.
  `layout_for` loses `kind:`; the order is the stored order completed by `Project::PANELS`
  (`LEAD` stays only if something still reads it), and `hidden` is the stored list or `[]`, minus
  `ALWAYS`.
- [ ] `app/models/project.rb`: `KINDS`, the inclusion validation, `kind:` in `panel_layout`.
  `derived_cover_node_id` reads a constant on `Project`: `COVER_ROLES = %w[image model].freeze`.
  Rewrite its comment (no preset).
- [ ] `Project::Discovery` and `Projects::AdoptionsController`: no `kind:`.
  `Project::FolderListing`'s header comment about a user-less project for `suggest_for`: remove
  the sentence; keep the signature unless nothing else needs it.
- [ ] `ProjectsController`: the `?kind=` filter, `@project_kinds`, `:kind` in `project_params`.
  `projects/index.html.erb`: the kind chips and params. `_card.html.erb`: the kind badge.
  `_form.html.erb`: the kind select and its hint.
- [ ] Welcome wizard: `WelcomeController::FILES_KINDS`, the kind select in
  `welcome/projects/new.html.erb`, `:kind` and the forced `print` in
  `Welcome::ProjectsController`. Keep both tracks working; only the kind goes.
- [ ] `_layout_bar.html.erb` and `Projects::PanelsController`: "Reset to defaults", and a notice
  with no kind in it. `Projects::LayoutScoped`: no `kind_label`.
- [ ] MCP: `kind` leaves `Render.project`, `CreateProject`, `UpdateProject` and the
  descriptions. `docs/guides/mcp.md` follows.
- [ ] CSS: `.project-kind`, `.welcome-kind`, and any rule only the removed markup used.

**Tests**

- [ ] `test/models/project/kind_test.rb`: delete the suggest tests (:43-96), the preset and
  override tests (:98-193) and the hero tests (:665-672); drop `kind:` from every remaining
  `layout_for` call. Same in `layout_document_test.rb`.
- [ ] Rewrite or remove the kind parts of: `project_hub_audit_test.rb` (:24-110),
  `projects_flow_test.rb` (:690-789), `welcome_test.rb` (:106-137), `project/page_test.rb`,
  `project/discovery_test.rb` (:391-446), `project_adoptions_test.rb` (:119-131),
  `project_panels_test.rb` (:293-300), `project_page_test.rb` (:603-612), `project_test.rb`
  (:226, :262), `system/onboarding_test.rb`, `file_attachment_classify_test.rb:119`,
  `mcp/projects_tools_test.rb:18`, `where_files_come_from_test.rb:245`, `project/hub_test.rb:169`,
  and the preset-hidden comparison in `page_query_budget_test.rb`.
- [ ] New, each mutation-checked:
  - a project with no stored layout shows the panels in `Project::PANELS` order with nothing
    hidden;
  - a print-style project (a model and an image attached, no chosen cover) derives the **image**
    as its cover, and a chosen cover still wins;
  - `PATCH /projects/:slug` with `project[kind]=laser` is ignored without error.

---

## Task 6: `Project::Kind` is `Project::PanelLayout`

**Commit message:** `Project::Kind is Project::PanelLayout: no kinds are left in it`

A mechanical rename and nothing else. No behaviour changes; no test is added or removed.

- [ ] `git mv app/models/project/kind.rb app/models/project/panel_layout.rb` and
  `git mv test/models/project/kind_test.rb test/models/project/panel_layout_test.rb` (these two
  `git mv` calls are the only git commands you may run).
- [ ] The module becomes `Project::PanelLayout`; the test class follows. Rewrite the file's
  header comment: it describes how a project's panels are arranged, not kinds.
- [ ] Replace every reference: `Project::Kind` everywhere, and a bare `Kind` inside the
  `Project` namespace. Search `app/`, `lib/`, `config/`, `test/`, `docs/invariants/`,
  `docs/guides/`, `CLAUDE.md`. Do not edit `docs/superpowers/` or `db/migrate/`.
- [ ] `grep -rn "Project::Kind\|project_kind_test\|kind_test" app lib config test docs/invariants docs/guides CLAUDE.md`
  returns nothing.
- [ ] `bin/rails zeitwerk:check` passes.

---

## Close-out (the orchestrator)

- [ ] After each task: `git status --porcelain`, `git diff --stat`, read the diff, one capped
  quality review (execute-plan.md §3), commit with pathspecs.
- [ ] Bare `bin/ci`. The three backend legs report identical run counts.
- [ ] Rehearse both migrations on a copy of the live share database (memory: "Rehearse a
  migration on a copy of the live share DB").
- [ ] `/finish-branch`, then `bin/log arc --from-pr <n>`.
