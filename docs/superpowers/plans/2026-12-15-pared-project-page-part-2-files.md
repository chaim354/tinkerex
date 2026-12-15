# The project page, pared down, part 2: implementation plan

> **For agentic workers:** execute with `.claude/commands/execute-plan.md` (CLAUDE.md §15), which
> overrides any generic subagent loop. Tasks run **in order, one at a time**: they share files.
> One implementer owns a task end to end. The orchestrator commits; an implementer never does.

**Goal:** Ship change 4 of the pared-down project page: one Files section, a row per subfolder
with its five newest files, on the maker's page and the public page.

**Architecture:** One object, `Project::FilesSection`, defines the section for both pages. It asks
`Project::FolderListing` one new question, the newest files of each top-level folder, in one
windowed query. Folder panels, their views, the column browser, Recently changed and the Photos,
Schematics and 3D models panels are deleted. Which folders a visitor sees moves off the layout
onto its own column.

**Tech stack:** Rails 8, Hotwire (Turbo, Stimulus), Minitest, SQLite in dev and test.

**Spec:** `docs/superpowers/specs/2026-12-15-pared-project-page-part-2-files-design.md`. Read it
first. The spec lists five commits; this plan splits its fourth in two (Task 4 removes views,
Task 5 draws the section), so each commit leaves the app working.

---

## Rules for every task

**Read before you touch.** CLAUDE.md §14a (the caller's half), §14d, §14e and §15. Then the
invariant file for the paths you edit:

- any template, class name or stylesheet: `docs/invariants/design-system.md`;
- tiles, thumbnails, version stacks, `app/models/previews/`: `docs/invariants/files-preview.md`;
- `Project::FolderListing`, Loose, filing notes, intake: `docs/invariants/project-intake.md`.

**Line numbers in this plan are from the branch's start** (`f912890e`). Earlier tasks move them.
Find each site by its symbol or text.

**Never run** `git commit`, `git checkout`, `git restore`, `git stash`, `git reset` or
`git clean`. Earlier tasks may be uncommitted in the same files, and those commands destroy them.

**Mutation-check every guard you add** (CLAUDE.md §15), this way:

1. Copy the file you will break to the scratch directory named in your brief.
2. Break the production code the new assertion guards. Run the test. It must go **red**. Keep the
   failure output for your report.
3. Copy the snapshot back. Run `diff` against it to confirm. Delete `tmp/cache/bootsnap*`.
4. Run the test again. It must be green.

A guard that says something does **not** happen is mutation-checked by making it happen.

**Running tests.** A bare `bin/rails test` errors without a library path:

```bash
LIBRARY_PATH=$(mktemp -d) LIBRARY_BACKEND=share bin/rails test test/path/one_test.rb
```

Before you report, run these, one at a time, and report each result line:

```bash
bin/ci test
```

```bash
bin/ci system
```

```bash
bin/ci style
```

```bash
bin/rails zeitwerk:check
```

**Fixtures.**

- A project folder in a test is built from catalog rows, never through the port: use the house
  helper `project_folder_rows!` (grep `test/` for it). `ensure_library_folder!` in a test is a
  real mkdir and goes red on the s3 and chunk_remote legs only.
- An assertion about an upload control branches on `port_writable?`: chunk_remote renders the
  presigned flow.
- A test of "newest first" must use files whose **name order disagrees with their date order**,
  or it cannot fail. Set `updated_at` with `update_columns` to times hours apart. Never compare
  timestamps at `.to_i`.

**Migrations.** Lightweight classes inside the migration, no app model or constant, no SQL one
database owns. `update_columns`, so `updated_at` does not move. After `bin/rails db:migrate`,
check that the diff of `db/schema.rb` holds **only** the intended hunks and the version line;
Rails 8.1.4 re-dumps columns in physical order, so restore any unrelated hunk by hand. A
migration test drives `.new.up` / `.new.down` directly and calls `down` first, because the test
database is already past the migration: model it on
`test/models/drop_project_kind_migration_test.rb`.

**Shell.** The shell is zsh: quote every glob, and do not rely on `$VAR` word-splitting. Run
repo-editing Ruby as `LANG=en_US.UTF-8 ruby -Eutf-8:utf-8`.

**Templates.** Never write a closing ERB tag inside an ERB comment (CLAUDE.md §14d). Spell hash
arguments out in ERB (`key: key`), never the shorthand at the end of a tag. The strings in this
plan use the curly quotes the app already uses: “ and ”.

**Sweep the prose.** When you change a behaviour, grep for every comment, doc and test name that
describes the old one and fix them in the same task. Do not leave a comment describing code that
is gone. Comments say what is true now and why; they do not narrate this change.

**Do not touch** anything under `app/controllers/v1/`, `test/integration/v1/` or `app/mcp/`.
Those tests must pass unedited. `V1::ProjectsController#project_json` is an explicit list, so a
new column does not reach the desktop client; confirm that, do not change it.

**Deleting a test file** is right only when every test in it is about a deleted feature. Where a
file mixes, delete the dead tests and keep the rest.

---

## Task 1: Hiding a folder from visitors is a publishing setting

**Commit message:** `Hiding a folder from visitors is a publishing setting, on its own column`

Today `Project::Publication::HiddenFolders#hidden_dir?` asks the layout whether a top-level
folder's panel is hidden (`layout.hidden?(folder_key(id))`). After this task it asks the project.
Folder panels still exist until Task 5; hiding one in the editor now only arranges the maker's
page.

**Migration:** `db/migrate/20261215140000_add_hidden_folder_ids_to_projects.rb`

```ruby
# frozen_string_literal: true

# Which of a project's top-level folders are left off its public page moves off the layout
# (`panels["hidden"]` held `folder:<node id>` keys) onto its own column, so a layout save can
# never publish a folder. Every folder hidden when this runs stays hidden. `panels` is not
# rewritten: its read is total and drops keys that no longer mean anything.
class AddHiddenFolderIdsToProjects < ActiveRecord::Migration[8.1]
  class Project < ActiveRecord::Base
    self.table_name = "projects"
    self.inheritance_column = nil
  end

  PREFIX = "folder:"

  def up
    add_column :projects, :hidden_folder_ids, :json
    Project.reset_column_information
    Project.where.not(panels: nil).find_each do |project|
      panels = project.panels
      next unless panels.is_a?(Hash)

      ids = Array(panels["hidden"]).map(&:to_s).select { |key| key.start_with?(PREFIX) }
                                   .map { |key| key.delete_prefix(PREFIX) }.reject(&:empty?).uniq
      project.update_columns(hidden_folder_ids: ids) if ids.any?
    end
  end

  def down
    remove_column :projects, :hidden_folder_ids
  end
end
```

**Model** (`app/models/project.rb`):

```ruby
  # The top-level folders left off the public page and the bundle, as folder node ids. Its own
  # column, never part of `panels`: a layout save, a reset and pasted layout text must not be able
  # to publish a folder. The read is total, like `panels`: the column is JSON nothing validates.
  # An id naming no current folder hides nothing, and a folder the list does not name is public.
  HIDDEN_FOLDER_CAP = 200

  def hidden_folder_ids = Array(self[:hidden_folder_ids]).grep(String)

  def hidden_folder_ids=(ids)
    self[:hidden_folder_ids] = Array(ids).map(&:to_s).reject(&:blank?).uniq.first(HIDDEN_FOLDER_CAP)
  end

  def folder_hidden?(node_id) = hidden_folder_ids.include?(node_id.to_s)
```

**Publication:**

- `HiddenFolders#hidden_dir?` ends `!depth_one.nil? && project.folder_hidden?(depth_one)`.
- `Publication#visible_panels` becomes the layout's order with fixed panels hidden by the layout
  and folder panels hidden by the project, tabs kept:
  `layout.order.reject { |key| layout.folder?(key) ? project.folder_hidden?(layout.folder_id(key)) : layout.hidden?(key) }`.
  Check every caller of `layout.visible`, `layout.hidden?` and `panel_visible?` under
  `app/models/project/publication*` and `app/views/public/`: none may still decide a **folder's**
  visibility from the layout.
- Rewrite the comments that say hiding a panel hides a folder from visitors:
  `hidden_folders.rb`, `publication.rb`, `panel_layout.rb` (the `FOLDER_PREFIX` paragraph and "A
  folder is hideable"), `public/projects/_page.html.erb`.

**Listing:** add a public reader to `Project::FolderListing`, off the walk, loading no row:

```ruby
  # The project folder's own subfolders, by name: `[[node_id, name], …]`. Off the walk, so it
  # loads no row.
  def subfolders = depth_one.map { |dir| [ dir.node_id, dir.name ] }
```

**The Publishing tab:**

- `Projects::PublishingTab#load_publishing` also sets `@folders`, the project's
  `folder_listing.subfolders` (empty with no folder). Keep `@folder_path` meaning what it means.
- `projects/_publish.html.erb` takes a `folders:` local. Inside the publish form, after the
  License field and before the warning, when `folders.any?`:
  - a `fieldset` with the legend “Folders left off the public page”;
  - one hidden field `project[hidden_folder_ids][]` with an empty value, so unticking every box
    clears the list;
  - one checkbox per folder, named `project[hidden_folder_ids][]`, its value the node id, ticked
    when `project.folder_hidden?(id)`, labelled with the folder's name;
  - one muted line: “A ticked folder is not listed on the public page or in the download. A
    direct link to one of its files still works.”
- `ProjectsController#project_params` permits `hidden_folder_ids: []`. The Details form sends no
  such key, so it leaves the list alone.
- The maker's page says so on the folder: in `projects/_folder_panel.html.erb`'s head, a muted
  “Hidden from the public page” when `@project.folder_hidden?(dir.node_id)`.

**Tests:**

- [ ] `test/models/add_hidden_folder_ids_to_projects_migration_test.rb`: a project whose `panels`
  is `{ "hidden" => [ "folder:abc", "bom", "folder:def" ] }` ends with
  `hidden_folder_ids == %w[abc def]`, its `panels` and `updated_at` unchanged; a project with no
  `panels`, with `panels` holding no `hidden`, and with a non-Hash `panels` end with `[]`.
  Mutation: skip the copy.
- [ ] `project_test.rb`: the reader is total (nil, a Hash, an array holding a number); the writer
  drops blanks and duplicates and caps the list.
- [ ] `publication_test.rb` and `public_project_test.rb`: a folder in `hidden_folder_ids` is absent
  from the public page, `shown_rows`, the bundle and the hero, and one of its files' own links
  still answers 200. Mutation: `folder_hidden?` answers false.
- [ ] A folder whose panel is hidden **in the layout only** is still on the public page.
- [ ] Saving a layout (`PATCH` the panels door with a draft) and resetting it (`DELETE`) leave
  `hidden_folder_ids` as it was. Mutation: make the door clear the column.
- [ ] `publishing_test.rb`: the rendered names are `project[hidden_folder_ids][]` for the empty
  field and each checkbox (CLAUDE.md §14d: assert the rendered field name); ticking one saves it;
  unticking all saves `[]`; a project with no subfolder renders no fieldset; a refused save
  re-renders the ticks as typed.
- [ ] The maker's page marks a hidden folder's panel.
- [ ] Every existing test that hides a folder through `panels` (`public_project_test.rb`,
  `public_bundle_test.rb`, `publication_test.rb`, `project_preview_test.rb`) hides it through the
  column instead.

**Derived guards:** `lib/schema_map.rb` and `docs/reference/schema-map.html` if they list
columns; run `test/schema_map_test.rb`.

---

## Task 2: Photos, Schematics and 3D models leave both pages

**Commit message:** `Photos, Schematics and 3D models leave the project page and the public page`

**Remove:**

- `Project::PANELS` and `Project::PANEL_LABELS`: the keys `photos`, `models`, `schematics`.
  `Project::PanelLayout::ALWAYS` is `%w[attachments]`; rewrite its comment.
- Partials `projects/_photos`, `_models`, `_schematics`, and `public/projects/_photos`,
  `_schematics`; their entries in `public/projects/_page.html.erb`'s `public_panels` map.
- `Project::Photos`, `Project::Models`, `Project::Page#models_panel`.
- `Project::Hub#photo_rows`, `#project_models`, `#model_cover_ids`;
  `Project::Publication#photo_rows`, `#kicad_rows`.
- `Projects::ModelsController`, `app/views/projects/models/`, and its route. In
  `Models::ProjectsController`, the `return_to=project` answer and the `anchor: "models"` it lands
  on, if the deleted picker was their only caller. The model page's own attach and detach
  (`models/_projects`) stay and must keep passing their tests.
- The styles only those partials used (`.models-panel`, `.project-model`, `.project-photos`,
  `.public-photos`, `.schematics-list`; `.photo-cell` only if nothing else uses it;
  `.kicanvas-stage` stays, the file page uses it).

**Keep painted:** a Log entry draws its photos from `@hub.page_thumbs`
(`projects/_log_entry.html.erb`), and until now those ids reached the union only through
`photo_rows`. `Project::Hub#page_thumbs` gains its own term for them: the entries' attachment node
ids that are in `page_nodes`. The public page already has that term.

**Layout text.** `Project::LayoutDocument::RETIRED_PANELS` gains three entries, so text this app
exported still applies:

```ruby
  RETIRED_PANELS = {
    "publish" => "Publishing has its own tab now; that entry was skipped.",
    "photos" => "The Photos panel was removed; that entry was skipped.",
    "models" => "The 3D models panel was removed; that entry was skipped.",
    "schematics" => "The Schematics panel was removed; that entry was skipped."
  }.freeze
```

**Tests:**

- [ ] Delete `project_models_panel_test.rb` and `photos_test.rb`; delete the Photos, Schematics
  and models-panel tests in `project_page_test.rb`, `public_project_test.rb`,
  `publication_test.rb`, `hub_test.rb`, `page_test.rb`, `kicanvas_preview_test.rb` (its two panel
  tests; the file-page tests stay), `page_query_budget_test.rb`, `maker_page_thumbnails_test.rb`,
  `project_hub_audit_test.rb`, `system/shell_test.rb`.
- [ ] New: a Log entry's photo whose thumbnail is ready is painted on the project page. Mutation:
  drop the new `page_thumbs` term.
- [ ] New: layout text holding `- panel: photos` between two panels applies, returns the note
  once and keeps both panels in order; the same for a draft carrying the key `models`. Mutation:
  remove the entry from `RETIRED_PANELS` (it must become an error).
- [ ] New: a project whose stored `order` and `hidden` name `photos`, `models` and `schematics`
  renders its page and its public page, with no such section on either.
- [ ] The model page still attaches a model to a project and detaches it (existing tests, unedited
  unless they posted `return_to=project`).

**Derived guards:** `test/model_methods_test.rb` (the `Project::Models` entry),
`test/rest_actions_test.rb`, `test/css_hygiene_test.rb`, `test/stimulus_hygiene_test.rb`,
`test/integration/web/template_hygiene_test.rb`.

**Docs:** `docs/invariants/files-preview.md` (the line naming `projects/_schematics.html.erb`,
about :97), `docs/invariants/design-system.md` (the default-width paragraph names Photos, about
:273), the comment in `projects/_panel_slot.html.erb` about Photos and Schematics.

---

## Task 3: The public page draws one Files section

**Commit message:** `The public page draws one Files section: a row per folder, five newest files`

### The listing's new question

`app/models/project/folder_listing.rb` gains three public readers. This is a reference
implementation: adjust it until the tests pass, and keep its properties (one query, constant in
folders and files; backups out; ranked newest first inside the database).

```ruby
  # One row of a page's Files section before its files load: the project folder itself (its own
  # root files) and each of its subfolders. `dir_ids` is the folder and every dir beneath it.
  Group = Data.define(:node_id, :name, :path, :repo, :dir_ids)
  # One group's newest files, newest first, and how many files it holds in all.
  Newest = Data.define(:total, :nodes)

  # The folder's own root first, then its subfolders by name. Off the walk: no row loads.
  def file_groups
    return [] unless @folder_id

    [ Group.new(node_id: @folder_id, name: nil, path: @path, repo: @root_repo, dir_ids: [ @folder_id ]) ] +
      depth_one.map do |dir|
        Group.new(node_id: dir.node_id, name: dir.name, path: @tree.path_for(dir.node_id),
                  repo: @repo_root_ids.include?(dir.node_id), dir_ids: subtree_ids(dir.node_id))
      end
  end

  # { group node_id => Newest } for every group holding a file, in ONE query whatever the number
  # of folders or files: each group's newest files, ranked in the database and cut at the group's
  # share of the tile cap. Not part of the name-ordered listing (`tree`, `all_rows`), whose cut
  # would hide exactly the newest files of a large folder. Backups are out: a page draws them in
  # one place of their own (`#backups`). `skip:` group ids are left out before the cap is shared.
  #
  # A group always gets at least one tile, so its `total` (COUNT(*) OVER its partition) is read
  # off a returned row and is never a guess.
  def newest_by_group(skip: [])
    skipped = skip.map(&:to_s).to_set
    groups = file_groups.reject { |group| skipped.include?(group.node_id) }
    sizes = groups.map { |group| group.dir_ids.sum { |id| @counts.fetch(id, 0) } }
    caps = groups.zip(self.class.share(@file_cap, sizes)).filter_map do |group, share|
      [ group, [ share, 1 ].max ] if sizes[groups.index(group)].positive?
    end
    return {} if caps.empty?

    table = Node.arel_table
    group_of = Arel::Nodes::Case.new
    caps.each { |group, _| group_of.when(table[:parent_node_id].in(group.dir_ids)).then(Arel::Nodes.build_quoted(group.node_id)) }
    newest = Arel::Nodes::Window.new.partition(group_of).order(table[:updated_at].desc, table[:node_id].asc)
    ranked = files_in(caps.flat_map { |group, _| group.dir_ids }).where.not(*backup_names_sql)
               .select(table[Arel.star], group_of.as("files_group"),
                       Arel::Nodes::NamedFunction.new("ROW_NUMBER", []).over(newest).as("rank_in_group"),
                       Arel.star.count.over(Arel::Nodes::Window.new.partition(group_of)).as("group_total"))
    limit = Arel::Nodes::Case.new(table[:files_group])
    caps.each { |group, cap| limit.when(Arel::Nodes.build_quoted(group.node_id)).then(Arel::Nodes.build_quoted(cap)) }
    limit.else(0)
    Node.from(ranked, :nodes).where(table[:rank_in_group].lteq(limit)).to_a
        .group_by { |node| node[:files_group] }
        .transform_values { |nodes| Newest.new(total: nodes.first[:group_total].to_i, nodes: nodes.sort_by { |node| node[:rank_in_group] }) }
  end

  # A node's folder as a display path relative to this folder: "" at its root, "laser/tiles"
  # beneath. What a Row carries as `section`.
  def section_for(node)
    dir = path_for(node).to_s
    dir == @path ? "" : dir.delete_prefix("#{@path}/")
  end
```

with, private:

```ruby
  def subtree_ids(dir_id) = [ dir_id ] + @walk_children[dir_id].flat_map { |child| subtree_ids(child.node_id) }
```

`bin/ci scan` runs Brakeman: build the SQL from Arel nodes as above, with no string
interpolation, so it raises no new warning.

### The section

`app/models/project/files_section.rb`:

```ruby
# The Files section of a project page: the files at the top of the folder ("Loose"), then one row
# per subfolder, each holding its newest files from anywhere beneath it. The one definition for
# the maker's page and a visitor's, so the two cannot disagree about which files a row holds or
# what order the rows come in. Every file is in exactly one row; backups are in none, because a
# page draws them in a row of their own or not at all.
#
# `hidden:` are folder node ids left out, a visitor's page's hidden folders. The top of the
# folder is never left out: nothing offers to hide it.
#
# One query for every row (Project::FolderListing#newest_by_group), asked on first read.
class Project::FilesSection
  PEEK = 5 # the tiles a row shows before it is opened

  # One row. `rows` are Project::FolderListing::Row, newest first, at most the row's share of the
  # tile cap; `total` is every file the folder holds. `dir_ids` is the folder and every dir
  # beneath it.
  Folder = Data.define(:node_id, :name, :path, :repo, :loose, :dir_ids, :total, :rows) do
    def repo? = repo
    def loose? = loose
    def empty? = total.zero?
    # The cap left some of this folder's files out.
    def cut? = rows.size < total
    def newest_at = rows.first&.node&.updated_at
  end

  def initialize(listing, hidden: [])
    @listing = listing
    @hidden = hidden.map(&:to_s).to_set
  end

  # The files at the top of the folder, or nil when it holds none.
  def loose = groups.find { |folder| folder.loose? && !folder.empty? }

  # The subfolders: the one whose newest file changed most recently first, then the empty ones
  # by name.
  def folders
    @folders ||= groups.reject(&:loose?).sort_by do |folder|
      [ folder.empty? ? 1 : 0, -(folder.newest_at&.to_f || 0), folder.name.to_s.downcase, folder.node_id ]
    end
  end

  # Every row with something in it, in page order.
  def filled = [ loose, *folders.reject(&:empty?) ].compact

  # Every file the section holds, drawn or not.
  def total = groups.sum(&:total)

  # Every Row the section draws. Each row's first PEEK come first: the thumbnail backfill budget
  # is spent in order (Previews::ThumbnailMap), and those are the tiles on screen.
  def rows
    @rows ||= filled.flat_map { |folder| folder.rows.first(PEEK) } + filled.flat_map { |folder| folder.rows.drop(PEEK) }
  end

  private

  def groups
    @groups ||= begin
      kept = @listing.file_groups.reject { |group| group.node_id != @listing.folder_id && @hidden.include?(group.node_id) }
      newest = @listing.newest_by_group(skip: @listing.file_groups.map(&:node_id) - kept.map(&:node_id))
      kept.map do |group|
        found = newest[group.node_id]
        Folder.new(node_id: group.node_id, name: group.name, path: group.path, repo: group.repo,
                   loose: group.node_id == @listing.folder_id, dir_ids: group.dir_ids,
                   total: found ? found.total : 0,
                   rows: found ? found.nodes.map { |node| row(node) } : [])
      end
    end
  end

  def row(node)
    Project::FolderListing::Row.new(node: node, attachment: nil, linked: false, section: @listing.section_for(node))
  end
end
```

`Project::Page` gains nothing: the pages build the section from the listing they already hold.
Add `Project::FilesSection` to `test/model_methods_test.rb` only if that guard requires an entry
for a new nested object; read the guard first.

### Publication

- `def files = @files ||= Project::FilesSection.new(listing, hidden: project.hidden_folder_ids)`.
- `#thumbs`: the term `shown_rows.map(&:node_id)` becomes `files.rows.map(&:node_id)`. Grep
  `pub.thumbs.thumb(` in `app/views/public/` and `app/views/projects/` and confirm every painter's
  ids are still in the union.
- `#visible_panels` drops folder keys: a folder is a row in Files now.
- Remove `#folder_sections`, `#loose_rows`, `#folder_dir`, `#repo_cards`, `#sections_under`, and
  `#flatten_dirs` if nothing else calls it.
- `#shown_rows`, `#shown?`, the bundle, the feed, the CSV and `permits?` are untouched.

### The public templates

- `public/projects/_files.html.erb` is rewritten: nothing when `pub.files.total.zero?`; else one
  `section.panel.files-panel#attachments` with the head (title through `panel_title`, the count
  `pub.files.total`), the intro, then `pub.files.filled` each through a new partial
  `public/projects/_files_row.html.erb` (locals `pub`, `folder`).
- A row: a head with an `h3` (the folder's name, or “Loose”) and its count
  (`pluralize(folder.total, "file")`); the first `PEEK` rows as tiles; when the row holds more
  rows than `PEEK`, a native `details` whose `summary` reads “Show all 11” (`folder.total`), or
  “Show 60 of 143” when `folder.cut?`, and “Show fewer” when open (two spans, swapped by CSS on
  `details[open]`); inside it the remaining tiles, then when `folder.cut?` the line “Showing 60
  of 143 files.”
- A tile is what `public/projects/_folder_panel.html.erb`'s tiles branch draws today: a link to
  `pub.view_url_for(id)` holding `files/thumb` (with `url: pub.preview_url_for(id)`, the only
  spelling allowed there) and the name, plus one muted sub-line from a helper both pages use:

```ruby
  # The line under a tile's name in a Files row: the file's size, after the folder it sits in when
  # that is beneath the row's own ("tiles · 468 KB").
  def file_tile_sub(folder, row)
    size = number_to_human_size(row.node.size)
    inner = folder.loose? ? "" : row.section.to_s.delete_prefix(folder.name.to_s).delete_prefix("/")
    inner.empty? ? size : "#{inner} · #{size}"
  end
```

- Delete `public/projects/_folder_panel.html.erb`, `public/projects/_repo_card.html.erb`, the
  repository-card tail and the folder branch in `public/projects/_page.html.erb`, and rewrite
  that file's comments about folder panels.
- Styles: put the row's rules where `docs/invariants/design-system.md` says a selector shared by
  two pages belongs, and delete the public rules nothing uses now (`.public-section`,
  `.public-files`, `.public-tiles` if unused). `test/css_hygiene_test.rb` decides.

**Tests:**

- [ ] `test/models/project/files_section_test.rb`, on rows built with `project_folder_rows!`:
  - a folder of eight files whose names sort opposite to their dates: `rows` are newest first and
    `total` is 8. Mutation: order by name.
  - a file in `laser/tiles` is in the `laser` row with `section == "laser/tiles"`, and in no
    other row. Mutation: give each group only its own dir.
  - a backup is in no row and in no total. Mutation: drop the backups filter.
  - `folders` runs most recently changed first, empty folders last by name; `loose` is nil for a
    root with no file and is never hidden by `hidden:`.
  - `hidden:` removes a folder and its files from `folders`, `rows` and `total`.
  - with `file_cap: 6` over two folders of ten files, each row holds three files, `cut?` is true
    and `total` is 10.
  - the query count is the same for 2 folders of 3 files and for 6 folders of 12 files, using the
    helper `page_query_budget_test.rb` uses. Assert constancy, never a literal.
- [ ] `public_project_test.rb`: rewrite the files, folders and hidden-folder tests for the
  section. Pin: five tiles then the rest inside `details`; “Show all 8”; a tile's href is the
  view URL and its picture the preview URL, both carrying `k` on an unlisted project; an empty
  folder has no row; a project with no files has no section; a hidden folder has no row and its
  file's link still answers; no repository card and no per-folder panel.
- [ ] `publication_test.rb`: tests of the removed readers go; `files` honours
  `hidden_folder_ids`.
- [ ] `page_query_budget_test.rb`: the public page's count is constant in folders and files.
- [ ] `public_bundle_test.rb` passes unedited apart from fixtures.

**Derived guards:** `test/model_methods_test.rb`, `test/css_hygiene_test.rb`,
`test/integration/web/template_hygiene_test.rb`.

---

## Task 4: Panel views go

**Commit message:** `Panel views go: a panel draws tiles, and the column browser leaves`

After this task no panel has a view. Folder panels still exist (Task 5 removes them) and draw
tiles with their click-through.

**Remove:**

- `projects/_view_toggle.html.erb`, `projects/_file_rows.html.erb`,
  `projects/_repo_browser.html.erb`, `app/javascript/controllers/filebrowser_controller.js` (and
  its `.repo-browser` styles). `lib/file_chooser.js` and `LibraryChildrenController` stay: the
  file chooser uses them.
- `Project::VIEWS`, and in `Project::PanelLayout`: `offered_views`, `default_view`,
  `stored_views`, the `views` and `shelf_views` fields, `Layout#view_for`. `layout_for` stops
  reading `over["views"]`.
- **Version stacks must not go with them.** `PanelLayout.stacks?(key)` is
  `offered_views(key).any?` today. It becomes: Files and every folder panel stack
  (`key == "attachments" || key.start_with?(FOLDER_PREFIX)`).
- `Project::Hub`: the `draft:` option, `#draft_panel`, and the browser arm of
  `#untiled_panel_ids` (a hidden folder panel is still untiled).
- `ProjectsController`: `draft_view`, `switched_panel`, `switched_panel_streams`,
  `@switched_panel`, and the draft and stream branches of `#show`.
- `Projects::PanelsController`: the `view[...]` door (`update_view`, `view_pair`, `in_place`).
  `PATCH` saves a layout draft and nothing else.
- The route `layout/panel` and whatever only it reached.
- `projects/_panel_slot.html.erb` (`data-view`, `offered`), `projects/_panel_strip.html.erb` (the
  view buttons and the `offered` local), `layout_editor_controller.js` (`view`, `setView`,
  `panelUrl`, the `view` key in `draft()`, the `setView` call in `adopt()`), and the
  `data-layout-editor-panel-url-value` attribute in `projects/show.html.erb`.
- `projects/_attachments.html.erb`, `_attachment_group.html.erb` and `_folder_panel.html.erb`
  draw tiles only; the `view` local goes. `panel_at_controller.js` loses `carry` if the toggle
  form was its only user.
- **The shelf's view setting**, which only chose a folder panel's default view: the View menu in
  `settings/shelves/_shelf_card.html.erb`, `:default_view` in `Settings::ShelvesController`'s
  permitted params, the `normalizes` and `validates` lines in `Shelf`, `view` in
  `Shelf::Catalog::Entry` and its pluck, and the sentence about a shelf's view in
  `settings/shelves/index.html.erb`. The `shelves.default_view` column stays until Task 6 drops
  it; nothing reads or writes it after this task.

**Layout text.** `Project::LayoutDocument::ATTRIBUTES` is `%w[title intro width hidden]`. A
`view:` on an entry in pasted text is skipped with one note, “Panels have no views now; that
setting was skipped.”, and is never an error (the format's rule is that a misspelling is an
error, so `view` needs its own retirement, like `RETIRED_PAGE_KEYS`). A draft entry carrying
`view` is accepted and the key ignored. `Save#column` writes five maps, no `views`. Export
writes no `view:`.

**Tests:**

- [ ] Delete `project_panels_test.rb` if every test is the view door (keep any that pin the
  layout save or reset), `system/panel_view_switch_test.rb`, `system/repo_browser_test.rb`.
- [ ] Remove the view tests in `panel_layout_test.rb`, `layout_document_test.rb`,
  `project_layout_editor_test.rb`, `hub_test.rb`, `project_page_test.rb`,
  `project_attachments_test.rb` (list view), `system/page_editor_test.rb`,
  `settings_shelves_test.rb`, `shelf_test.rb`, `shelf/catalog_test.rb`,
  `project_shelves_test.rb`.
- [ ] New: with no view anywhere, Files and a folder panel still draw a version stack
  (`version_stacks_pages_test.rb` may already pin this; if so say which test). Mutation:
  `stacks?` answers false.
- [ ] New: pasted layout text with `view: list` on an entry applies with the note, once.
  Mutation: remove the retirement (it must become an error).
- [ ] New: a draft carrying `view` saves, and the stored `panels` has no `views` key.
- [ ] New: a project whose stored `panels["views"]` says `list` and `browser` renders tiles and
  no view buttons, on the page and in the editor.
- [ ] `version_stacks_pages_test.rb`, `system/version_stacks_test.rb` and
  `system/thumbs_poll_batch_test.rb` pass, edited only where they pressed a view button.

**Derived guards:** `test/stimulus_hygiene_test.rb`, `test/rest_actions_test.rb`,
`test/css_hygiene_test.rb` (`.view-toggle` stays a component: the Files page and the width
buttons use it).

**Docs:** `docs/invariants/design-system.md` (the rule that a panel's view buttons switch it in
place, about :283-304, goes), `docs/invariants/files-preview.md` (stacking "never per panel",
about :900), the comments in the files above.

---

## Task 5: The maker's page draws one Files section

**Commit message:** `The project page draws one Files section; folder panels go`

### The page

`projects/_attachments.html.erb` is rewritten around `@hub.files`
(`Project::FilesSection.new(listing)`, every folder). Keep, as they are today: the section's id
`attachments` and its classes, the head (title, “Open folder →”, the root repository's badge,
Commits and History, Rescan library, Attach existing), the folder-in-the-trash note, the filing
notes, the scan-reload element, the root repository card, the missing-attachments line, and the
"Not every subfolder was listed." line when `dir_cap_hit?`. The head gains the folder's file
count (`@hub.listing.total`). Add nothing the spec does not name.

One `div` carrying `data-controller="thumbs filemenu stack"` wraps every row, so one instance of
each serves the whole section.

**Rows, through a new partial `projects/_files_row.html.erb`** (locals `folder`, `notes`):

1. `@hub.files.loose`, when there is one: named “Loose”, with the muted note “At the top of the
   folder”. The README's row is in it. `notes` are `@hub.listing.loose_filing_notes(...)`, asked
   only where filing will run, as today; the caption under the row keeps today's three sentences
   and their conditions.
2. `@hub.files.folders`, each: its name linked to `files_path(folder: folder.node_id)`, its
   count, “repo” with Commits and History when `folder.repo?`, and “Hidden from the public page”
   when `@project.folder_hidden?(folder.node_id)`. An empty folder draws its head and “Empty
   folder.”
3. Backups, closed, when any are left after the stacked ones join their stacks: a native
   `details`, “Backups (n)”, tiles.

**Inside a row:** the row's figures are `stack_figures(folder.rows, dir_ids: folder.dir_ids)`.
The first `Project::FilesSection::PEEK` figures are drawn; when there are more, a native
`details` holds the rest, its `summary` reading “Show all 11” (`folder.total`), or “Show 60 of
143” when `folder.cut?`, and “Show fewer” when open; when `folder.cut?` the line “Showing 60 of
143 files.” and a link “Open the folder”. Use the same markup and classes as the public row from
Task 3, so one set of rules styles both.

**The tile** (`projects/_file_tile.html.erb`) gains an optional `sub` local: one muted line under
the name, `file_tile_sub(folder, row)`. Everything else about the tile (the link, the menu data,
the note, the stack role and its buttons) is unchanged, and `_stack_tile` keeps rendering it.

### The hub and the controller

`Project::Hub`:

- `def listing = @listing ||= project.folder_listing` (no `shown!`).
- `def files = @files ||= Project::FilesSection.new(listing)`.
- `#stacks`: `Node::VersionStacks.for_records(user, project.stacking? ? (files.rows + listing.backups).map(&:node) : [])`.
- `#stacked_backups` stays keyed by the backup's parent folder.
- `#page_thumbs`: the union is the section's rows (`files.rows`, already visible-first), the
  backups the Backups row draws and those inside stacks, the Log entries' live photos, the
  README's images, and the live cover. One `ThumbnailMap` call.
- `#menu_node_ids`: every tile, `files.rows` and the backups.
- `#panel_layout` is the saved layout; `#panel_labels` is `Project::PANEL_LABELS`.
- Remove the `at:` option and `#panel_paths`, `#panel_at`, `#recent_files`, `#repo_cards`,
  `#shown_dir_ids`, `#untiled_panel_ids`, `#dirs_without_tiles`, `#stacking_rows`,
  `#stacking_dirs`, `#tile_ids`, `#walk`, `#repo_dirs` and `#repo_roots` where the root card and
  the release tags no longer need them (the root card still needs the folder's own node; keep one
  query for it).
- Rewrite the class comment's three rules: the first (no row before the folders are declared) is
  gone.

`ProjectsHelper#stack_figures(rows, dir_ids: [])` joins the stacked backups of every dir in
`dir_ids`. Remove `panel_frame_id`, `panel_at`, `FOLDER_LINK_ACTION`, `panel_folder_link_data`
and `panels_with_group_heads`.

`ProjectsController#show` loses `open_folders`, `frame_panel_key` and the frame render; delete
`projects/panel_frame.html.erb`. `projects/show.html.erb` loses the `panel-at` wrapper;
`projects/_panel_body.html.erb` loses its folder branch; `projects/_panel_groups.html.erb` yields
its keys with no shelf headings.

Delete `projects/_folder_panel.html.erb`, `_folder_tile.html.erb`, `_folder_path.html.erb`,
`_attachment_group.html.erb` if the Backups row does not use it,
`app/javascript/controllers/panel_at_controller.js`, and the styles only they used.

### The listing and the layout

`Project::FolderListing`: remove `shown!` and `@shown`, the two-pot branch of `#allocate`,
`#panel_folders`, `#panel_folder_names` (its callers read `#subfolders`), `#walk_path`,
`#shelf_entries`, `#recent_files`, and `#loose_total` / `#loose_hidden_count` if nothing reads
them. Rewrite the class comment: the cap is split tree-fair for the name-ordered listing, and the
Files section's tiles are `#newest_by_group`'s. `Shelf::Catalog.by_name` and its `Entry` lose
their last caller: delete them and their tests.

`Project::PanelLayout`: the vocabulary is `Project::PANELS` and tab keys. Remove `FOLDER_PREFIX`,
`folder_key`, `Layout#folder?`, `#folder_id`, `#holds_repo?`, `#stacked?`, `#shelf_group_for`,
`.stacks?`, the `repo_ids`, `shelf_groups`, `root_repo` and `stacks` fields, the folder splicing
in `stored_order` / `default_order`, and the `folders:`, `root_repo:` and `stacks:` arguments of
`layout_for`. `FULL_BY_DEFAULT` is `%w[readme attachments]` and `default_width(key)` takes no
`repo:`. Rewrite the module comment.

`Project#panel_layout` and `#visible_panels` take no arguments. `Project::Publication#layout` is
`project.panel_layout`, and `#visible_panels` is `layout.visible`.

`Project::LayoutDocument`: no `folder_names`. A `- folder: name` entry in pasted text and a
`folder:` key in a draft are skipped with one note, “Folders are rows in Files now; that entry
was skipped.”, by `RETIRED_BLOCK_PREFIX`'s rule. Export writes no folder entry.
`Projects::LayoutScoped` builds the layout and the document without the folder names;
`projects/_panel_strip.html.erb` loses the folder's `name/`.

**Migration:** `db/migrate/20261215150000_widen_the_files_panel.rb`

```ruby
# frozen_string_literal: true

# Files holds every folder of the project now and is full width by default. A saved layout wrote
# every panel's width, defaults included, so a project saved while Files was half by default
# would draw the whole folder in one narrow column. That stored `half` becomes `full`; a maker
# who wants half can choose it again. `down` does nothing: the earlier width is not kept.
class WidenTheFilesPanel < ActiveRecord::Migration[8.1]
  class Project < ActiveRecord::Base
    self.table_name = "projects"
    self.inheritance_column = nil
  end

  def up
    Project.where.not(panels: nil).find_each do |project|
      panels = project.panels
      next unless panels.is_a?(Hash) && panels["widths"].is_a?(Hash) && panels["widths"]["attachments"] == "half"

      project.update_columns(panels: panels.merge("widths" => panels["widths"].merge("attachments" => "full")))
    end
  end

  def down; end
end
```

**Tests:**

- [ ] `project_attachments_test.rb` and the Files and folder parts of `project_page_test.rb`,
  rewritten for the section. Pin:
  - a row draws its five newest files, newest first, with a fixture whose names sort the other
    way, and the rest sit inside `details` under “Show all 8”;
  - a nested file is a tile in its top folder's row, with its sub-line naming the inner folder;
  - `README.md` is a tile in Loose with “A README stays at the project's root.”;
  - rows come most recently changed first, an empty folder last with “Empty folder.”;
  - Backups is closed and lists a backup from a subfolder;
  - a repository subfolder's row has “repo”, Commits and History, and no card;
  - a root repository keeps its badge, links and card;
  - a hidden folder's row says so;
  - no Recently changed row, no folder panel, no `turbo-frame`, no view button;
  - `?at[...]` on the URL is ignored and the page renders.
- [ ] `version_stacks_pages_test.rb`: a stack is one of the five tiles of its row and opens onto
  its members; a backup that stacks is in the stack and not in Backups. Mutation: pass no
  `dir_ids` to `stack_figures`.
- [ ] `page_query_budget_test.rb`: the project page's count is constant in folders and files.
- [ ] `hub_test.rb`, `folder_listing_test.rb`, `panel_layout_test.rb`,
  `layout_document_test.rb`, `project_layout_editor_test.rb`, `project_tabs_test.rb`,
  `project_scan_button_test.rb`, `readme_panel_test.rb`, `maker_page_thumbnails_test.rb`,
  `project_preview_test.rb`: tests of removed things go, the rest are rewired.
- [ ] Delete `project_shelves_test.rb`, `system/project_panel_navigation_test.rb`.
- [ ] `system/page_editor_test.rb`, `system/version_stacks_test.rb`,
  `system/thumbs_poll_batch_test.rb`, `system/project_scan_reload_test.rb`: rewired. Add one
  system test: pressing “Show all” reveals the sixth tile and the control reads “Show fewer”.
- [ ] New: pasted layout text holding `- folder: laser` applies with the note, once; a draft
  holding a `folder:` key saves with the note. Mutation: remove the retirement.
- [ ] New: with no stored width Files is `full`; a stored `half` for another panel is honoured.
- [ ] `test/models/widen_the_files_panel_migration_test.rb`: a stored `half` for `attachments`
  becomes `full`, other widths and keys are untouched, `updated_at` does not move, and a project
  with no widths is not written. Mutation: skip the write.

**Derived guards:** `test/stimulus_hygiene_test.rb`, `test/css_hygiene_test.rb`,
`test/rest_actions_test.rb`, `test/model_methods_test.rb`,
`test/integration/web/template_hygiene_test.rb`.

**Docs:**

- `docs/invariants/project-intake.md`: restate the cap rule (about :277-298): the name-ordered
  listing splits `FILE_CAP` tree-fair; the Files section's tiles are one windowed query sharing
  the same cap between rows; `shown!` and its "only what is on screen" rule are gone. The
  Recently changed paragraph (about :270) goes. The README is in Loose (about :322), with its
  note. The Loose filing notes paragraph (about :253) names the new partial.
- `docs/invariants/design-system.md`: default widths (about :273): Files and the README are full,
  every other panel half; the repository exception is gone.
- `docs/invariants/files-preview.md`: stacks are drawn by the Files section's rows (about :880,
  :907).
- `app/views/welcome/_tour_files.html.erb` and `app/views/landings/show.html.erb`: the alt text
  that says a project page shows "its recently changed files".

---

## Task 6: Shelf views and shelf groups go

**Commit message:** `Shelf views and shelf groups go: they arranged folder panels`

**Migration:** `db/migrate/20261215160000_drop_shelf_views_and_groups.rb`

```ruby
# frozen_string_literal: true

# A shelf's view chose how its folder's panel opened on a project page, and a shelf group put its
# shelves' panels under one heading. A project page has no folder panels now, so neither setting
# does anything. Shelves themselves, their extensions and filing are untouched.
class DropShelfViewsAndGroups < ActiveRecord::Migration[8.1]
  def up
    remove_index :shelves, :shelf_group_id
    remove_column :shelves, :shelf_group_id
    remove_column :shelves, :default_view
    drop_table :shelf_groups
  end

  def down
    create_table :shelf_groups do |t|
      t.string :name, null: false
      t.integer :position, default: 0, null: false
      t.integer :user_id, null: false
      t.timestamps
      t.index [ :user_id, :name ], unique: true
    end
    add_column :shelves, :default_view, :string
    add_column :shelves, :shelf_group_id, :integer
    add_index :shelves, :shelf_group_id
  end
end
```

Read `db/schema.rb` first: if either table carries a foreign key, remove it in `up` and restore it
in `down`.

**Remove:** `ShelfGroup`, `User`'s `has_many :shelf_groups`, `Shelf`'s `belongs_to :shelf_group`
and `group_is_this_users`, `Settings::ShelfGroupsController` and its routes, the grouping in
`Settings::ShelvesPage`, the group sections, the “New group” form and the Group menu in
`settings/shelves/`, `:shelf_group_id` in the permitted params, and every sentence that says what
a group or a shelf's view does (the page's intro, the controller's comment, `Shelf`'s comment,
the help page if it names them). The Shelves page lists every shelf under its `h1`, by position
then name, with headings one level up where the group's `h2` is gone.

**Tests:** delete `shelf_group_test.rb`; remove the group tests in `settings_shelves_test.rb` and
`shelf_test.rb`; fix the fixtures that build groups (`template_hygiene_test.rb` about :469,
`page_query_budget_test.rb` about :1514).

- [ ] `test/models/drop_shelf_views_and_groups_migration_test.rb`: after `down` then `up`, the
  table and both columns are gone and a shelf row made before `up` still has its name and
  position.
- [ ] The Shelves page renders every shelf with no View or Group menu, and adding an extension,
  renaming and removing a shelf still work (existing tests).

**Derived guards:** `lib/schema_map.rb`, `docs/reference/schema-map.html`,
`test/schema_map_test.rb`, `test/models/tenant_cleanup_test.rb` (about :60, :161),
`test/models/structural_orphan_test.rb` (about :121), `test/rest_actions_test.rb`,
`test/model_methods_test.rb`, `test/architecture_invariants_test.rb` if it lists the model.

**Docs:** `CLAUDE.md` §5 drops `shelf_groups` from the table list; run
`test/docs_hygiene_test.rb`.

---

## Close-out (the orchestrator)

1. Bare `bin/ci`. All gates, and the three backend legs' run counts identical.
2. `db/schema.rb` against the branch's start: only the new column, the two dropped columns, the
   dropped table and the version line.
3. Rehearse the three migrations on a copy of the live share database, and load every project
   through `Project::Hub` and `Project::Publication`.
4. In a browser, on that copy: a project page, “Show all”, a stack, the Publishing tab's
   checklist, a preview of the public page, the layout editor, Settings → Shelves.
5. Push, open the PR against `claude/pared-project-page` (or `main` once part 1 has merged), and
   file the arc with `bin/log arc --from-pr <n>`.
