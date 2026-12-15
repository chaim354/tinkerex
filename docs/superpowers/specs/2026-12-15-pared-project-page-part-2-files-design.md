# The project page, pared down. Part 2: one Files section

**Date:** 2026-12-15 · **Status:** decided in conversation, awaiting the owner's go-ahead on this spec
**Follows:** PR #586 (part 1), and is stacked on its branch until that merges.

## The owner's request

> "do 2-7"

This is change 4 of the nine listed for the project page, the one part 1 left for its own PR:

> Files are the folder: one row per subfolder, newest first, five files each. A row opens in
> place to show the rest. Every file appears once.

Decided with the owner (2026-12-11), and drawn in the mockup they approved:

- **The public page gets the same single Files section.**
- **Hiding a folder from visitors becomes a checklist in the Publishing tab.** A folder hidden
  today stays hidden.
- **The Photos, Schematics and 3D models panels leave both pages.**
- **Rows:** a Loose row first for the files at the top of the folder (the README among them), one
  row per subfolder, and one closed Backups row last.

Changes 1, 8 and 9 were not asked for: the layout editor, the on-demand panels and the three-tab
edit form stay. The editor gets smaller here only because the things it arranged get fewer.

## What the live library holds

The owner's account on the share deployment, from the 2026-12-09 backup:

| | Count |
|---|---|
| Projects | 14, all private, so no page is public today |
| Subfolders in one project | up to 7 |
| Projects past the 300-file page cap | 3 (612, 381 and 322 files) |
| Project folders that are git repositories | 5; no subfolder is one |
| Photos panel | on 7 projects, up to 24 pictures |
| KiCad files (the Schematics panel) | 0 |
| 3D models panel | 14 cards on 5 projects; 2 are models attached from outside the folder |
| Version stacks | 13, on 3 projects |
| Backups | 5, on 2 projects |
| Saved layouts | 6; three use the list or browser view on a folder panel |
| Folders hidden with the editor | 0 |
| Shelves with a view or a group | 0 |

## What the page draws today

For one project the page draws its folder in up to eight places: a Files panel (a Recently changed
row, the loose root files, Backups), one panel per subfolder with its own tiles, list or column
browser and click-through into deeper folders, and three panels that show the same folder again by
type (Photos, Schematics, 3D models). One file can appear three times.

## The Files section, on the maker's page

One section, keyed `attachments` as today, with the same head: the title, the file count, "Open
folder →", and the Rescan library and Attach existing buttons. A project whose folder is a git
repository keeps its badge, Commits and History in the head, and its repository card under it.
The notes that sit under the head today stay: the folder is in the trash, what the last filing
pass did, and the scan-in-progress reload.

**Rows, in this order:**

1. **Loose**, when the top of the folder holds a file. It reads "At the top of the folder".
   `README.md` is in it: every file appears once, and the README is a file. The filing notes stay
   ("design/x.svg already exists — rename one to file it", "A README stays at the project's
   root.") and so does the one-line caption about the next scan.
2. **One row per subfolder**, the folder whose newest file changed most recently first. An empty
   folder is last and reads "Empty folder."
3. **Backups**, closed, when there are any. It lists every backup in the folder wherever it sits,
   as today.

**A folder row** is:

- the folder's name, linked to that folder in the Library, and its file count. The count is the
  whole subtree, without backups;
- "repo", Commits and History when the folder is a git repository;
- "Hidden from the public page" when it is (see Publishing below);
- **its five newest files as tiles**, newest first, from anywhere beneath the folder. A tile is
  the thumbnail, the name and the size; a file from a nested folder also says which
  (`tiles · 468 KB`). A tile opens the file, and the right-click menu is the one it has today;
- **"Show all 11"** when it holds more than five. Pressing it shows the rest in place, under the
  first five, and the control then reads "Show fewer". It is a native `<details>`, so it works
  with no script and costs no request.

"Newest" is the file's last change as the catalog records it (`updated_at`), the order Recently
changed uses today.

**Version stacks stay.** Where the project stacks versions, a stack is one tile that opens in
place onto its members, exactly as now, and counts as one of the five. A backup that stacks with a
file beside it joins that stack instead of the Backups row, as now. Stacking is still the
project's one setting; it no longer depends on a panel offering views.

**The page cap stays at 300 tiles** and is shared between the rows, the smallest rows filled
first. A row the cap cut reads "Show 60 of 143" where it would read "Show all", and says under its
tiles when open: "Showing 60 of 143 files. Open the folder". Only the three projects past the cap
today will see either.

**Every row is the same in the editor.** Edit mode draws the section as the page does.

## What leaves the maker's page

- **A panel per subfolder**, with click-through into deeper folders (`?at[…]`), the path bar, the
  folder tiles and the Turbo frames that carried them. The Library is where a folder is browsed.
- **Views.** Tiles, List and Browser, their buttons, the door that saved a view and the stream
  that redrew a panel. The section draws tiles.
- **The column browser** (`projects/_repo_browser`, `filebrowser_controller.js`). The project page
  was its only user, so it leaves the app. The Library's own folder pages are unchanged.
- **Recently changed.** Every row is newest first, so the row repeated the page.
- **Photos.** Pictures are tiles in their folders. A Log entry still shows its own photos.
- **Schematics**, with its inline KiCad preview. A schematic is a tile, and its own page has the
  full viewer.
- **3D models**, and "Add model", which only that panel offered. A model's own page still lists
  its projects and still attaches and detaches. The two models attached from outside a folder
  (on `catan` and `stargate`) stop showing on the project page, like every other file attached
  from elsewhere since 2026-11-19.
- **The card of a repository in a subfolder** (its rendered README and latest commit). The row
  keeps "repo", Commits and History. No project of the owner's has one.

## The public page

The same section, read-only: the title, the count, then Loose and one row per subfolder with five
tiles and the same "Show all". A tile opens the file's public page, which has the viewer and
Download. There is no Backups row, no stack, no note and no folder link, since a visitor has no
Library. A folder with nothing to show is left out, and so is the whole section.

The per-folder panels, their list view with a Download button per row, the Photos and Schematics
panels and the repository cards leave the public page. The bundle, the feed, the BOM CSV and the
file route are unchanged, and a file's own link still works exactly as it does now.

## Hiding a folder from visitors

Today a folder leaves the visitor's page and the bundle when the maker hides its panel in the
layout editor. There is no panel to hide any more, so the choice moves to where publishing is
decided.

- **The Publishing tab** gains one fieldset, "Folders left off the public page", with a checkbox
  per subfolder. It appears when the project folder has subfolders. Ticking a folder hides it from
  the public page and the bundle; a direct link to one of its files still works, as today, and the
  fieldset says so.
- **The setting is a new column**, `projects.hidden_folder_ids`: a JSON list of folder node ids.
  It is not part of the layout, so saving a layout, resetting it or pasting layout text never
  touches it. A folder the list does not name is public, so a new folder is public by default, as
  today. An id that names no current subfolder hides nothing.
- **Rename behaves as it does now.** The list holds node ids. On share and s3 a renamed folder
  gets a new id and comes back onto the public page until it is ticked again; the code already
  records that as a disclosure path, and this change neither adds nor removes it.
- **The maker's page marks a hidden folder's row**, so the state is visible where the files are.

## The layout editor and layout text

The editor arranges nine fixed panels and tabs: README, Files, Log, To-dos, Bill of materials,
Wiring, Releases, Sheets, Calculations.

- **Files cannot be hidden**, as today. It is the only such panel now that Photos is gone.
- **Files is full width by default**, like the README: it now holds every folder. A width can
  still be chosen. Every other panel stays half by default.
- **The strip loses its view buttons**, and the draft loses `view`. The door that rendered one
  panel in an unsaved view (`layout/panel`) goes.
- **Layout text** no longer writes folder entries or `view:`. Text that names them is still
  accepted, each skipped with a note and never an error, because this app exported such text:
  a `folder:` entry, a `view:` setting, and the panels `photos`, `models` and `schematics`.

## The migrations

Three small ones, each in the commit that needs it, adapter-neutral and written with their own
lightweight classes.

1. **Hidden folders** (commit 1). Adds `projects.hidden_folder_ids`. For every project it copies
   each `folder:<id>` in the stored `hidden` list into the new column, so a folder hidden today
   stays hidden.
2. **The width of Files** (commit 4). Sets a stored width for Files to `full`: a saved layout
   recorded `half` as the default of the day, and Files at half width would now hold the whole
   folder in one narrow column.
3. **Shelves** (commit 5). Drops `shelves.default_view`, `shelves.shelf_group_id` and the
   `shelf_groups` table (see below).

Nothing else in `panels` is rewritten. Keys that name folders, views and the three panels are
dropped on every read, as unknown keys always were, and the next Save writes the column without
them.

On the owner's library the first copies nothing (no folder is hidden), the second resets three
widths, and the third finds no shelf with a view or a group.

## Shelf views and shelf groups go

A shelf is a folder name the filing pass files into, and that stays. Two of its settings exist only
to arrange folder panels: a shelf's **view** ("how its panel opens on a project page") and its
**group** ("puts its shelves' panels under one heading"). With no folder panels neither does
anything, and no shelf in the live library has either. Settings → Shelves loses the View and
Group menus, the group sections and the "New group" form; `ShelfGroup`, its controller and
`Shelf::Catalog`'s view and group readers go. Shelves, their extensions and filing are untouched.

## How it is built

- **`Project::FilesSection`** is the one definition of the section for both pages: the Loose row,
  the folder rows in order, each with its total and its newest files. The maker's page asks for
  every folder; the public page asks for it without the hidden folders.
- **One query loads the tiles**, whatever the number of folders or files: the newest files of each
  row, ranked inside the database (`ROW_NUMBER`, which SQLite and Postgres both have) and cut at
  each row's share of the cap. It is a second question to the same folder walk, as Recently
  changed was, so the name-ordered listing that README links, the bundle and releases read is
  unchanged.
- **`Project::FolderListing` gets simpler.** `shown!`, the two-pot split of the cap, `walk_path`,
  `panel_folders` and the shelf lookup go. The maker's page and the public page now load the
  listing the same way.
- **`Project::PanelLayout` gets simpler.** Folder keys, views, shelf defaults, the repository
  widths and the stacking flag leave the layout; `layout_for` needs only the stored column.
- **`Project::Hub` and `ProjectsController#show`** lose the open-folder state, the draft view, the
  frame and stream answers and the photo, model and recent-file readers.
- **Thumbnails** are still one `ThumbnailMap` call per page. The five visible tiles of every row
  go first, because the backfill budget is spent in order.

Nothing here reads the port on a page that did not already, and no read touches the WAN for
metadata (CLAUDE.md §2). The v1 API and the MCP tools are unchanged: neither exposes panels,
views, folders or shelf settings.

## Guards and tests

- Whole test files that go with their feature: `project_panels_test` (the view door),
  `project_shelves_test`, `project_models_panel_test`, `photos_test`, `shelf_group_test`, and the
  system tests `project_panel_navigation_test`, `panel_view_switch_test` and `repo_browser_test`.
- Rewritten for the new section: `project_attachments_test`, the folder and layout parts of
  `project_page_test`, `public_project_test`, `publication_test`, `public_bundle_test`,
  `folder_listing_test`, `hub_test`, `panel_layout_test`, `layout_document_test`,
  `project_layout_editor_test`, `page_query_budget_test`, `settings_shelves_test`.
- Derived guards that must be edited, not loosened: `lib/schema_map.rb`, `tenant_cleanup_test`,
  `structural_orphan_test`, `model_methods_test`, `rest_actions_test`, `stimulus_hygiene_test`,
  `css_hygiene_test`, `docs_hygiene_test`.
- New assertions, each mutation-checked (CLAUDE.md §15):
  - a row draws its five newest files, newest first, when the folder holds more, with a fixture
    whose name order disagrees with its date order;
  - a file in a nested folder is in its top folder's row and in no other;
  - the page's query count is constant in the number of folders and of files;
  - a folder hidden in the Publishing tab is absent from the public page and the bundle, and its
    file's own link still answers;
  - the migration leaves a folder hidden through `Project::Publication` that was hidden before it,
    and saving a layout afterwards does not unhide it;
  - a stack counts as one of the five, and opens onto its members;
  - pasted layout text naming a folder, a view or a removed panel is accepted with a note.
- The three backend legs must report identical run counts; green means bare `bin/ci`.

## Docs

- `docs/invariants/project-intake.md`: the cap-sharing rule is restated for rows (the `shown!`
  rule and the Recently changed paragraph go), and the README is in Loose.
- `docs/invariants/design-system.md`: the default widths, and the view-switch rule, which goes.
- `docs/invariants/files-preview.md`: the Schematics line goes; stacks are drawn by the Files
  section.
- `CLAUDE.md` §5 drops `shelf_groups` from the table list.
- The welcome tour and the landing page's alt text stop describing "recently changed files".

## Commits, in order

Each leaves the app working on its own.

1. Hidden folders are a publishing setting (the column, the migration, the Publishing tab).
2. Photos, Schematics and 3D models leave both pages.
3. The public page draws one Files section.
4. The maker's page draws one Files section; folder panels, views and the column browser go.
5. Shelf views and shelf groups go.

## Deploy note

The shelves migration drops columns the previous release reads on every project page, so the old
container can error on a project page between the migration and the switch, as with `kind` in
part 1.

## Not in this PR

- Changes 1, 8 and 9. The layout editor, tabs, layout text, the on-demand panels and the edit
  form's three tabs stay.
- Uploading into a subfolder from a row. The top bar's Upload still saves to the project folder,
  and filing moves the file.
- Sorting or filtering inside the section. The Library does both.
- The desktop client.
