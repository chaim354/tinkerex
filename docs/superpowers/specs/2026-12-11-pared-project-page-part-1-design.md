# The project page, pared down. Part 1: blocks, kinds, description, status, labels

**Date:** 2026-12-11 · **Status:** decided in conversation, awaiting the owner's go-ahead on this spec
**Follows:** PR #585 (`Project::Hub`). **Part 2** (one Files section) gets its own spec and PR.

## The owner's request

> "do 2-7"

That is items 2 to 7 of nine changes listed for the project page:

| # | Change | Where |
|---|---|---|
| 1 | One fixed page; the layout editor goes | not asked for; the editor stays |
| 2 | No content blocks | **this spec** |
| 3 | No project kinds | **this spec** |
| 4 | Files are the folder: one Files section | part 2 |
| 5 | The README is the description | **this spec** |
| 6 | Status becomes Archive; no stats line, eyebrow or badges | **this spec** |
| 7 | Tasks become To-dos; the Build log is renamed | **this spec** |
| 8 | BOM, wiring, releases, sheets, calculations leave the page | not asked for; they stay |
| 9 | Edit becomes one short form | not asked for; the three tabs stay |

Decided with the owner (2026-12-11):

- **Two PRs.** This one carries 2, 3, 5, 6 and 7, one commit per change. Change 4 follows.
- **The Build log is called "Log"**, not "Notes". "Notes" already means notes on a file: the
  right-click menu on every file tile offers "Add note", and search has a Notes group.
- For part 2: the public page gets the same single Files section, folders hidden from visitors
  move to a checklist in the Publishing tab, and the 3D models panel leaves the page.

## What the live library holds

The owner's account on the share deployment, from the 2026-12-09 backup:

| | Count |
|---|---|
| Projects | 14, all private |
| Content blocks | 1: a file block on `pc-case` embedding `walnut-pc-case.html` |
| Kind | 7 other, 3 mixed, 2 print, 1 cnc, 1 electronics |
| Status | 12 planning, 1 active, 1 archived |
| Description present | 4, two of them test text |
| Saved layouts | 6; each already stores its own `hidden` list |
| Tasks | 4 todo, 1 doing, 13 done |
| Build log entries | 4 note, 1 milestone |

## The constraint that shapes 5, 6 and 7: the installed desktop client

An installed desktop client cannot be upgraded in step with its server (CLAUDE.md §8). The client
in `tinkerex-client` today:

- requires `status` as a string on every project (`maker.rs`, not optional), filters with
  `?status=`, and offers a five-value status select;
- has a To do / Doing / Done task board whose one button cycles `todo → doing → done`, so a server
  that stored `doing` as `todo` would leave a task unable to reach `done`;
- edits a project's description and sends a build log entry's `entry_type`.

So **no column leaves for changes 5, 6 and 7, and the v1 API does not change at all.** These
three are changes to the web pages and to the MCP tools. The data the client writes stays valid;
the web stops showing or editing it.

## 7. Tasks are To-dos; the Build log is the Log

**Labels.** `Project::PANEL_LABELS`: `tasks` reads "To-dos" and `build_log` reads "Log". That one
table feeds the panel heading, "+ Add panel", the layout editor's strip, the public heading and
the layout text's error messages. A maker's own panel title still wins.

**The To-dos panel** becomes a checklist:

- The heading, then "N open".
- Every task that is not done, in position order. A row is a check button, the title and Delete.
  Pressing the check button marks the task done.
- One always-visible field, "Add a to-do", and an Add button.
- A closed `<details>` reading "N done". Each row is a checked button, the struck-through title
  and Delete. Pressing the button reopens the task as `todo`.

The three status groups, the half-filled marker and the Todo / Doing / Done move buttons go. A
task the desktop client moved to `doing` shows as open, with nothing to mark it. The web sends
only `todo` and `done`.

**Strings.** Flashes and confirmations say "to-do" where they said "task": "Added the to-do
“…”.", "Checked off “…”.", "Reopened “…”.", "Deleted the to-do “…”.". The Log keeps "entry":
"Add entry", "Delete entry", "Added the log entry.". The help page and the account-deletion text
follow.

**README.** The template's last heading is `## Log`. The editor's insert buttons read "To-dos"
and "Log". The `tasks` region writes `- [ ]` / `- [x]` with no `*(doing)*` suffix and "No to-dos
yet." when empty. The `log` region writes entries with no `**Milestone:**` prefix and "No log
entries yet." when empty. A README file that already holds the old text is rewritten the next time
it is saved from the page, as regions always are.

**Public.** The panel heading follows the label. Feed items are titled "Log — YYYY-MM-DD".

**Unchanged on purpose:** the layout keys `tasks` and `build_log`, the README directives
`tinkerex:tasks` and `tinkerex:log`, DOM ids, routes, models, tables, `Task::STATUSES`,
`BuildLogEntry::ENTRY_TYPES`, the v1 API, and the MCP tools with their names, enums and
descriptions. The web build-log controller stops permitting `entry_type`, which no web form sends.

## 6. Status is Archive; the head loses its eyebrow, badges and stats line

**The page head** is the title, Edit, "+ Add panel", and the "Public page" link when the project
is published. Gone: the "Project" eyebrow, the status badge, the visibility badge and the stats
line. One marker stays: an archived project's page still says "Archived" beside the title, because
that is a state the maker has to be able to see.

**The edit form** loses its Status select. Archive and Unarchive stay in the Danger zone.

**The projects index** loses the Status sort and the status badge on each card. The archived view
stays. The "New" badge stays and means "discovered and not opened yet"; it no longer also requires
the `planning` status.

**Recent** lists every project that is not archived, under "Projects". A `done` project is no
longer left out.

**The public page** loses the status badge in its byline.

**The model keeps** the `status` column, its enum, `archive!`, `unarchive!` and `archived_at`, all
unchanged, because v1 serves them. The web's `project_params` stops permitting `status`.

**MCP** speaks of archiving only:

- `list_projects` takes `archived` (boolean) in place of `status`. Omitted, it lists everything,
  as today.
- `create_project` takes no status. `update_project` takes `archived` (boolean).
- Every project it returns carries `archived` (boolean) and `archived_at`, and no `status`.
- The server instructions say: archive a project with `update_project` and `archived: true`.

## 5. The README is the description

The description is no longer shown or edited anywhere on the web:

- the paragraph under the project title, on the maker's page and the public page;
- the Description field in the project form, in the welcome wizard, and in the layout editor's
  page intro (which keeps the cover picker);
- the blurb on public project cards;
- search, which stops matching the description and stops printing it under a result.

Layout text that names `page.description` is still accepted: the key is skipped with a note, the
way a retired panel is.

**Kept:** the `description` column and the v1 API's reading and writing of it. One reader remains
on the web: "Write a README" still starts from the stored description, so a description written
before this change, or sent by the desktop client, becomes the first line of the README the maker
writes.

**MCP** drops `description` from `create_project`, `update_project` and `get_project`.

Nothing reads the README anywhere new. It is read through the port once per project page, as
today, and no index, card or search result shows an excerpt (CLAUDE.md §2: no read path may add a
port read per row).

## 2. Content blocks go

**What goes:**

- `ProjectBlock`, the `project_blocks` table, and `has_many` on `Project` and `User`.
- The editor's "Add block" menu, the block editor, the Markdown preview door
  (`Projects::BlockPreviewsController`) and the block arms of `layout_editor_controller.js`.
- The block arms of `Project::LayoutDocument` (entry, merge, save, export) and of `Project::Kind`.
- Block rendering on the maker's page and the public page, and the block readers on
  `Project::Hub` and `Project::Publication`.
- **The embed stack, whose only consumer was the File block:** `Files::EmbedsController`,
  `Public::Files::EmbedsController`, their routes and views, `layouts/embed`,
  `shared/_file_embed`, `file_block_frame_url` and `embed_url_for`. The HTML sandbox itself stays;
  the file page uses it.
- `FolderListing#folder_file_paths` and `Hub#folder_files`, which fed only the File block's picker.

**What stays, and has to be untangled:** tabs. The tab's `<template>` lives in
`projects/_block_templates` under the target name `blockTemplate`, and tabs share the `new-N` key
counter with blocks. The tab template moves to its own partial under the target `tabTemplate`.
"An entry with a kind is not a panel" keeps working for tabs alone.

**Layout text.** A pasted layout that names a `block:` entry is still accepted: the entry is
skipped with a note, the way a retired panel is.

**The migration** does three things, in this order, in one adapter-agnostic migration:

1. **Rescues written text.** For every project that holds a `text` or `link` block, it adds one
   Log entry: a first line saying content blocks were removed, then each text block's heading and
   body and each link block's title and URL, as plain text. `image` and `file` blocks are not
   rescued, because the file each one showed is still in the folder.
2. **Strips `block:` keys** from every project's stored `panels` (`order`, `hidden`, `widths`).
3. **Drops `project_blocks`.**

On the owner's library step 1 adds nothing: the one block is a `file` block.

## 3. Project kinds go

**What goes:**

- The `kind` column, `Project::KINDS`, the kind select in the project form and the welcome wizard,
  the kind filter chips and the kind badge on the projects index.
- `Project::Kind::PRESETS`, `LABELS`, `HERO_ROLES`, `suggest`, `suggest_for` and `preset_hidden`.
  Discovery and adoption stop guessing a kind.
- `Project::HiddenRows`, the "Also in this project" line, its helpers, and its sentence in
  `docs/invariants/design-system.md` rule 14.
- `kind` in the MCP tools (`create_project`, `update_project`, and every project returned).

**One default layout.** With no presets, a project whose layout was never saved shows the fixed
panels in `Project::PANELS` order, and nothing is hidden by default. An empty on-demand panel is
still absent, which is the rule that already kept an unused BOM off the page. "Reset" reads "Reset
to defaults".

**The migration keeps every page as it is today.** A preset still applies to a row whose stored
`panels` has no `hidden` key. Before the column is dropped, for each project whose kind is laser,
print, cnc or electronics:

- if `panels` has no `hidden` key, the kind's hidden set is written into it;
- if the kind is electronics, the electronics order (schematics and wiring first) is written into
  it. A stored order that names only some of the fixed panels is completed in that order, because
  the preset placed the unnamed ones after it that way.

The preset table is copied into the migration, frozen. This matters most off the maker's page: a
preset-hidden BOM is also hidden from the public page, the feed, the bundle and the public BOM
CSV, and dropping the preset without this step would publish it.

**The cover.** `derived_cover_node_id` prefers an image, then a model, for every project. Today a
print project prefers a model and an electronics project a board. A print project with photos and
no chosen cover will show a photo where it showed a model render. A chosen cover still wins; 3 of
the owner's 14 projects have one.

**The module is renamed.** `Project::Kind` keeps the layout machinery (the `Layout` data class,
folder and tab keys, widths, views, `layout_for`) and no kinds. Its last commit in this PR renames
it `Project::PanelLayout`, with `kind_test.rb` following, as a mechanical change on its own.

## Guards and tests

- Whole test files that go with their feature: `project_block_test`, `project_blocks_test`,
  `page_blocks_test` (system), `file_embed_test`, `embedded_files_test` (system).
- Derived guards that must be edited, not loosened: `lib/schema_map.rb`, `tenant_cleanup_test`,
  `structural_orphan_test`, `ENUM_ATTRIBUTES` in `architecture_invariants_test`, `css_hygiene_test`,
  `model_methods_test`, `rest_actions_test`, `stimulus_hygiene_test`, `docs_hygiene_test`.
- New assertions, each mutation-checked (CLAUDE.md §15):
  - the migration for kinds leaves a laser project with no saved layout hiding the same panels,
    on the maker's page and through `Project::Publication`;
  - the migration for blocks writes a text block's body into a Log entry and leaves no `block:`
    key in `panels`;
  - a task in `doing` renders among the open to-dos;
  - the v1 project and task JSON are unchanged (the existing v1 tests already pin them; they must
    pass untouched);
  - pasted layout text naming `block:` or `page.description` is accepted with a note.
- The three backend legs must report identical run counts; green means bare `bin/ci`.

## Docs

- `CLAUDE.md` §5 drops `project_blocks` from the table list.
- `docs/invariants/files-preview.md` loses its File block section.
- `docs/invariants/design-system.md` rule 14 loses the `HiddenRows` sentence.
- `docs/invariants/project-intake.md` restates the New badge rule without `planning`.
- `docs/guides/mcp.md` follows the MCP schema changes.

## Commits, in order

1. To-dos and Log (7)
2. Status is Archive (6)
3. The README is the description (5)
4. Content blocks go (2)
5. Project kinds go (3)
6. `Project::Kind` is `Project::PanelLayout`

## Not in this PR

- Change 4. The folder panels, their views, the Photos, Schematics and 3D models panels and the
  public page's files are all untouched here.
- Changes 1, 8 and 9. The layout editor, the on-demand panels and the three-tab edit form stay.
- The desktop client. A later client release can drop the status select, the Doing column, the
  entry-type picker and the description field; only then can their columns leave.
