# Editing and committing in a repository

§14a/§14b/§14d material for the git surface a maker sees on a repository they brought into the
library, kept out of CLAUDE.md because it binds inside one subsystem; the story is in the record
(§11, `tinkerex#178`). Read this before touching `app/models/git/`, `app/models/library/working_tree.rb`,
`app/controllers/repo_commits_controller.rb`, `app/views/repo_commits/show.html.erb`,
`app/controllers/repo_histories_controller.rb`,
`FilesController#update`, `app/controllers/files/{histories,revisions,restores}_controller.rb`, `test/support/git_repo_fixture.rb`,
or `app/javascript/controllers/{editor,diffview,history}_controller.js`.

Each section below states what breaks when it is undone rather than what the code does: most of
these read as tidiable and are not. Two sections are not rules. The second section records where
editing is allowed without a repository — **read it before assuming any refusal in this file still
gates `FilesController#update`; one of them does not.** The last records a known imprecision so the
next reader recognises it instead of half-fixing it.

## Bytes the catalog tracks go through the port; bytes git owns never do

The file write is `Addons::LibraryOutput.write_bytes!(..., replace: true)` — the port, which
reuses the node. The git write is rugged, straight into `.git`: blobs, trees, the commit, the index.
The two never swap doors. Only the PATH crosses, from `FileLayer::Share#absolute_path` into
`LocalRepo#workdir`.

Both directions fail, and only one of them fails loudly:

- **Routing the git write through the port** stops at `Share#observable!`, which refuses `.git` and
  everything beneath it (`Library::RepoMetadata.marker_prefix`) with
  `NotFound: "…" is a reserved path the library scan does not index`. That refusal is deliberate,
  not an oversight to work around: an unobservable path holding a live node is §14b's wedge, which
  trips the mass-deletion guard and refuses that scan and every scan after it.
- **Routing the file write around the port** — a plain `File.write`, or a delete-then-create
  "replace" — orphans every attachment, BOM link and tag on that node, because all of them are keyed
  on `node_id` (§14a). Nothing errors and nothing logs.

## The Markdown exception: a project's README is editable without a repository

**Not a rule: where editing is allowed outside a working tree.** Outside a working tree, a `.md` or
a `.txt` (`FilesController::EDITABLE_WITHOUT_HISTORY`) under `FilesController::EDITABLE_MAX_BYTES` is
editable on every backend. **Inside** a working tree any text file is editable — git is the undo.
The doors that write without a repository are `FilesController#update`,
`PATCH /projects/:project_id/readme` (`Projects::ReadmesController#update`, the project folder's own
README), `POST /files/text_files` (`Files::TextFilesController#create`, makes an empty file where the
maker is standing) and the workbook door below.

**`EDITABLE_WITHOUT_HISTORY` is deliberately narrow.** Outside a repository a save has no undo, so
only the maker's own prose is editable there; any other text file (a `.rb`, a slicer's `.gcode`, an
extensionless file) gets the read-only `codeview`. Widening it hands a maker a writable editor over a
file with no history, where reading is the common case.

**`EDITABLE_WITHOUT_HISTORY` is not a subset of `FileAttachment.text?`, and the two questions
differ.** `text?` asks *"can this be displayed as text"* and governs the VIEWER, which is
deliberately wide. The list asks *"is losing the previous contents of this acceptable"*. **The
SERVER enforces it** (`#update`, not only `@editable`): hiding the control is the courteous half,
and a door that only hid it would still take a hand-rolled PATCH — §14e's shape for the size cap,
whose real half is also on the server.

**The trade is named on the editor**, and the maker chooses with the cost in front of them: "This
library keeps no history for this file; saving replaces it." on share and s3, nothing on
chunk_remote, decided by `capabilities.versioned?`, and nothing inside a working tree either (git IS
the history there — the partial takes `in_repo` and renders nothing when it is true). Without the
exception the alternative is not "edit it somewhere safer" but no README at all.

**One partial, `shared/_no_history_note`, rendered twice:** the README editor
(`projects/_readme_editor`) and the file page's editable source view (`files/viewers/_code`, inside
its `editable` branch only — the read-only `codeview` branch and the visitor's page have nothing to
warn about). Keyed on the capability and never on an adapter class; one partial is what prevents a
second definition that renders everywhere or nowhere.

**On a `.md` file page the source view is behind a toggle.** The page opens on a Rendered view
(`files/_markdown_view`, `MarkdownFile`) and the editor, its note and its Save bar are the Source
pane, mounted while hidden — every rule in this file binds there unchanged. A Save in Source
announces itself (`editor:saved`), and pressing Rendered after one reloads the page, so the rendered
view is never of bytes the save replaced.

**What still holds on every one of these doors, and what breaks if you undo it.**

- **The bytes go through the port**, `Node::TextSave` → `Addons::LibraryOutput.write_bytes!`
  → `FileLayer#write` / the two-phase upload. Never `File.write`, never a delete-then-create: both
  orphan every attachment, BOM line and tag on the node, silently (§14a).
- **`replace: true`, so the node survives.** A README is attachable, taggable and BOM-linkable like
  any other file, and so is anything else the editor reaches.
- **The `base_token` stale check** — a 409 on the file page, an alert on the project page, one
  `Node::TextSave` result underneath. If the port's content token moved under the editor, the save is
  refused rather than discarding whatever moved it. It is only as fresh as the catalog's last
  observation: on share and s3 `stat` answers from the row, not the disk, so a desktop edit made
  after the last scan and before Save is overwritten. That window is §14b's bounded staleness, the
  no-history note names it to the maker, and closing it is a port question — do not "fix" it with a
  disk read in the door.
- **A `.lock` is still refused and never deleted**, and a detached HEAD or a half-finished
  operation still refuses — these doors do not touch `Git::LocalRepo` at all, so they inherit
  those refusals by not having a git path to skip.
- **Restore is still git-only** and still writes a pending edit rather than committing.
  `Files::RestoresController#create` keeps its own `root.nil?` refusal, which `FilesController#update`
  does not have, and that asymmetry is deliberate: a restore is undone by committing or reverting it,
  so a restore where there is no repository is a trap rather than a feature. There is no "undo" on
  the editor door, which is exactly what the note on it says.
- **A pending `RepoEdit` is recorded when the folder IS a working tree**, so a file saved in a
  repository shows up in the commit box like any other edit. **The doors stay branchless about
  this** because `Node::TextSave` records one only when a repo root is `present?` AND
  `local_worktree?` — a file outside a repository arrives with a nil root and gets no row. Drop that
  `present?` term and `repo_edits.repo_root_node_id`'s NOT NULL turns an ordinary save into a 500.
- **The 200,000-byte cap is the SERVER's**, read from `FilesController::EDITABLE_MAX_BYTES` rather
  than copied — and it is the only term left in `@editable` besides "is this text", so it is the only
  thing keeping `codeview` reachable on a signed-in file page at all. Raising `EDITABLE_MAX_BYTES`
  retires the read-only mount from the signed-in app for every file under the new cap.

**The README door is confined structurally, not by a name check.** It takes **no node id from the
client**: it resolves the file through `Readme.row_in(listing.loose)` — the same call the README
panel renders from — so the only file it can ever write is one of the six `Readme::NAMES` at the
project folder's root. There is no parameter to point somewhere else and no predicate to loosen;
keep it that way to keep this door's blast radius small. That door also expands the README's live
regions before writing (`Readme::Live`, `:file` mode): the snapshot between a region's markers is
regenerated on every Save from the project page and nowhere else — a save from the Files page or an
edit in Finder keeps the old snapshot until the next Save there.

**The workbook door.** `PATCH /files/:file_id/spreadsheet` (`Files::SpreadsheetsController#update`)
rewrites an `.xlsx` on every backend, repository or not; `EDITABLE_WITHOUT_HISTORY` is the TEXT
door's answer and does not govern it. The trade is named the same way, `shared/_no_history_note`
above the grid, keyed on `versioned?`. Everything in the list above holds because the save IS
`Node::TextSave` with the rebuilt bytes: the port (never a `File.write`), `replace: true`, the stale
check, a pending `RepoEdit` inside a working tree and nothing outside one. Do not give this door its
own write — a fourth copy is the drift §14d's named-service rule exists to stop. The workbook's own
rules are in `docs/invariants/files-preview.md`, "The workbook viewer".
## Ask `local_worktree?`, never `is_a?(FileLayer::Share)`

`local_worktree?` and `is_a?(FileLayer::Share)` give the SAME answer on all three backends today —
share true, s3 and chunk_remote false — so swapping one for the other changes no behaviour anywhere
and **no behavioural test can go red for it**. The only instrument that can see it is
`test/architecture_invariants_test.rb`'s `test_the_git_surface_never_branches_on_an_adapter_class`,
which scans `app/models/git/**`, `app/controllers/**` and `working_tree.rb`, skips comment
lines, and asserts each of the three arms is non-empty first.

The consequence is §14b's: `Library::ScanJob`'s gate was once an `is_a?(FileLayer::Share)` check,
it answered false for S3, and an S3 library was **silently never indexed**. Widening commits to
another backend is a new ANSWER in `FileLayer::Capabilities`, never a rewrite of the callers.

**`RepoCard` follows this rule outside the guard.** It asks `capabilities.local_worktree?` before
opening `LocalRepo.open` for git facts, as `RepoCommitsController`/`RepoHistoriesController` do — but
`app/models/repo_card.rb` is outside the `app/models/git/**` glob, so a class check written there
would NOT trip the guard; it is honoured by inspection only, like anything outside the three scanned
globs. Its README half, **`Readme`**, reads through the PORT (`FileLayer.current.read`, this file's
opening rule), never `File.read` against `LocalRepo#workdir`: a README is a catalog file, read on
every backend and not gated on `local_worktree?` at all — only the commit/tag facts are.

## `index.clear` is never written — and the index is never left untouched either

`Git::CommitPaths` seeds its builder from **HEAD's tree** and inserts only the selected paths;
`refresh_index` then updates only those entries. Three ways to undo that, each with its own damage:

| mutation | what breaks |
|---|---|
| `index.clear` + `add_all` | "commit these two files" becomes "commit whatever is lying around the maker's working tree". It passes every bytes-oriented test, because the bytes of the selected files are right; what is wrong is everything that came along. |
| leave the index alone after the commit | the index still holds the OLD blob for each committed path, so the maker's own `git status` reports it staged-and-different — the app reads as having half-done something. |
| `Rugged::Tree::Builder.new(repo)` with no source tree | the commit contains only the selected paths and **deletes the entire rest of the repository**. |

Only the ref update and the index write happen under a lock: objects are content-addressed and safe
to write early, and share is a network filesystem, where the lock is the risky part. Keep the
locked window that narrow.

**Each selected path is read ONCE, before either of them**, by `CommitPaths#read_entry`, and that one
answer (`{oid:, mode:}`, or nil for a file gone from the working tree) builds the tree AND refreshes
the index. A second read after the ref moves lets a write landing between the reads (the maker's
editor, desktop sync over SMB) commit one blob and stage another: `git status` then shows the path
staged-and-different, or a staged deletion nobody asked for, and nothing errors. Put a read back
into `#stage` or `#refresh_index` and `commit_paths_test.rb`'s "the index records exactly the blob
the commit recorded, even if the file changes after it was read" and its deletion twin go red.

## Compare content against HEAD's blob, never a stat

`LocalRepo#row_for` reads the file and compares bytes with HEAD's blob. `share` is a NAS over
SMB/NFS, where attribute caching can make a stat-based "unchanged" answer wrong; git's own stat
cache is an optimisation it can afford because it is talking to a local disk.

A wrong "unchanged" is not cosmetic: `RepoCommitsController#reconcile` treats `:unchanged` as proof
there is nothing to commit, so the row leaves the box **and its `RepoEdit` row is deleted**. The
maker's edit is then absent from the commit surface with nothing saying why.

## A `.lock` file is refused, never deleted

`LOCK_FILES` (`index.lock`, `HEAD.lock`) produce a refusal sentence that asks the MAKER to remove the
file if they are sure nothing is running. Deleting another process's lock corrupts repositories:
the lock is how git makes a ref or index update atomic, and removing it lets two writers race the
same ref. A refusal costs a click; a corrupted repository costs the repository.

The same method refuses a half-finished operation (`MERGE_HEAD`, `REBASE_HEAD`, `CHERRY_PICK_HEAD`,
`REVERT_HEAD`, `BISECT_LOG`) and a detached HEAD, and it is ONE method so `committable?` and the
message can never disagree about why. An unmounted share is not a refusal sentence — `FetchError` is
re-raised, and §14a maps it to 503.

## A truncated buffer is never editable, and the SERVER is what enforces it

`FilesController::EDITABLE_MAX_BYTES` (200,000) gates both `#show`'s `@editable` and `#update`.
`editor_controller.js`'s `MAX_BYTES` is the courteous half of the same rule, not the enforcing half:
a refusal that lives only in JavaScript is one `curl` walks straight past, and saving a truncated
buffer **truncates the file**. Keep the two numbers equal; if they ever drift, the server's is the
one that decides.

## `Library::WorkingTree` is the one definition of the ancestor walk

`Project::Attacher` asks it and compares against nil; never copy the walk. A second copy is the
drift §14d names a service to end: one question with two implementations, free to disagree. Four
rules come with the walk:

- **The root is the marker's PARENT**, which is why `Library::RepoMetadata` keeps the `.git`
  directory node indexed at all.
- **`present` and `kind: "dir"` are both load-bearing.** A tombstoned `.git` is not a working tree;
  a `.git` FILE is a submodule's or linked worktree's `gitdir:` pointer, and nothing here reads that
  pointer, so treating it as a marker would be right by accident and wrong by construction.
- **The walk is capped** (`MAX_ANCESTOR_WALK`): `parent_node_id` is a plain string column with no
  foreign key, so a cycle is representable and an uncapped loop is an infinite loop in a request.
- **The memo is on the PARENT, not the node**, and it is what keeps the sweep and the file page flat.

Answering the same question by scanning a folder's CHILDREN for `.git` — or dropping the memo — reads
identically on a three-file fixture and costs a query per sibling on a real repository. Pinned by
`test/integration/web/page_query_budget_test.rb`'s "files#show inside a repository does not grow
with the repository", which asserts constancy in N and never a literal.

## No file under `app/models/git/` reuses a name `tinkerex#161` used

The reverted feature is in history at `c3b2430^` (its branch, `claude/git-phase5-refinement`, is
deleted): `app/services/maker/git/repo.rb`, `text_diff.rb`, `tracking.rb`, `project_commit.rb`,
`pack_writer.rb`, `commit_info.rb`, `version_history.rb`, plus `app/models/maker/git_repo.rb`,
`app/jobs/maker/git/{commit_job,repack_job}.rb` and `docs/invariants/git-tracked-projects.md`.

Distinct filenames (`local_repo.rb`, `commit_paths.rb`, `history.rb`) are what make a restore or port
of one of those files land as a NEW file rather than an OVERWRITE of a class that answers a
different design — that one hydrates an ephemeral cache and writes packs, for a `maker_git_repos`
table this app does not have. **Nothing guards this**: no gate reads another commit.

## The inline diff is a REVIEW surface, not an editor

`mergeControls` is false, pinned by `assert_no_selector ".commit-diff .cm-chunkButtons"` in
`test/system/repo_editor_test.rb`. In the vendored bundle `rejectChunk` dispatches a document change
and is NOT gated by `EditorState.readOnly`, so the button would work on the buffer while nothing
posts it — the maker would click "Revert hunk", watch the lines return, commit, and the change would
still be on disk. `acceptChunk` is worse: it edits HEAD's side of the diff. Making revert real means
posting the reverted buffer through `PATCH /files/:id` with its `base_token`; that is a feature, not
a flag flip.

The vocabulary is inverted here and easy to ship backwards: `original` is HEAD's blob and the
document is the working tree, so a control for that direction says **"Revert hunk"** and never
"Reject". A screenshot cannot show the difference — only the word says which way the file moves.
CM6's supported way to relabel is the phrase facet, because the extension re-renders those buttons
whenever the chunks change.

## The history walk is always capped, and the cap is correctness rather than tuning

Over CIFS a cold walk costs roughly a network round trip per commit, so an uncapped walk is
unbounded in the size of the repository. So `Git::History` has no "all history"
call and must never grow one: both entry points take `walk_limit`, `MAX_WALK_LIMIT` (2,000) is the
ceiling "look deeper" cannot pass, and `Files::HistoriesController#history_walk_limit` clamps
whatever the query string asks for, so a caller cannot spell an unbounded walk however it tries.

Two things keep the guard from going vacuous, and both are easy to undo while the tests stay green:

- **Assert `walked`, never `entries.size`.** Returning few entries is not the same as looking at few
  commits, and only the second is what costs the seconds. `test/models/git/history_test.rb`
  asserts `result.walked` in both cap tests for exactly this reason.
- **The fixture must hold more commits than the cap** (`make_repo_with_commits!`). A walk that never
  reaches its limit proves nothing about the limit.

## History arrives by fetch after the render, and nothing waits on it

`files#show` renders the panel's mount point and no rows; the rows come from
`GET /files/:id/history` as JSON, driven by `history_controller.js` — the same shape
`codeview_controller` already uses for file bytes.

A walk costs a round trip per commit, and a "look deeper" walk at the ceiling is thousands of them,
so computing the list inside the render puts that in front of **every** file page in a repository, including the ones where
nobody opens the panel, and makes the ceiling unusable: the deep walk is affordable only because no
page is waiting behind it.

Moving it back into the render errors nothing and logs nothing — the JSON and the panel look
identical, and a request test cannot tell because the rows were never in the HTML. Only a clock sees
it. The same asynchrony is why the panel's own coverage has to be a system test: a request test can
assert the MOUNT exists (`test/integration/web/repo_history_flow_test.rb`, "the file page mounts the
history panel"), and a `data-controller` name that resolves to nothing is a silent no-op (§14d).

## `stopped` reaches the view, and only `:exhausted` licenses the word "none"

Path filtering is sparse: a capped walk can legitimately find nothing about a file with a long
history sitting just behind the cap. An empty `entries` therefore usually means *we stopped
looking*, and the panel must say "no changes to this file in the last N commits" and offer to look
further.

`Result#stopped` is `:exhausted | :limit | :walk_limit`, it crosses the wire verbatim in
`Files::HistoriesController#show`, and `#no_history` deliberately reports the refusal code instead —
"no_repo", "no_worktree", "unavailable" — because none of those conditions established that a file
has no history either.

Tidy it away — drop the "redundant" member, collapse it to a boolean, or report a constant — and the
panel says "no history" about a file with many changes. Nothing goes red: `entries` really is empty,
so every bytes-oriented assertion still passes. What catches it is `history_test.rb`'s "a capped
path walk can find nothing and reports walk_limit, not exhausted" and its flow-test twin, and both
depend on `make_repo_with_commits!`'s `touch_every` to make filtering sparse enough for that state
to be reachable at all.

## Path filtering compares against the FIRST parent only

A commit touches a path when the blob oid at that path differs from the oid at the same path in its
**first** parent. Absent in both is not a change, and `Rugged::TreeError` for a path a commit does
not contain is an ordinary absence rather than an error. A change that arrived through a merge is
therefore attributed once, to the commit that made it — which is what `git log` does by default.

Comparing against every parent looks more thorough and is wrong twice over: it lists the same change
again at the merge, and it **drops the root commit**, whose `parents` is empty so `any?` is false.

That mutation is invisible without a merge whose two spellings disagree, which is why
`make_repo_with_merge!` exists: the merge takes the MAINLINE version of `tracked.txt`, so it is
treesame to its first parent and not to its second. First-parent gives `[c1, c0]`; every-parent
gives `[m, c1]`. A merge fixture without that asymmetry makes the check unfalsifiable.

## Restore writes a pending edit and never commits

`POST /files/:id/restore/:oid` reads the old bytes with `blob_at`, writes them through
`Addons::LibraryOutput.write_bytes!(..., replace: true)` — the same door the editor's Save
uses, the one surviving `port_writable?` branch (§14d), and `replace: true` because reusing the node
is what keeps every attachment, BOM line and tag pointing at it (§14a) — and records a
`RepoEdit`. The maker then reviews it in the commit box like any other change.

A restore that committed directly would need its own message, its own refusals and its own undo, and
would put a version into history before anyone had looked at it. As a pending edit it is one click
from undone and rides a path that is already built, already tested, and already has a review step.

It is gated on `local_worktree?` even though the port writes on every backend, because a restore the
maker cannot then commit is a trap rather than a feature — and `chunk_remote` mirrors a repository's
`.git` into the catalog (§14b), so that is a state a real deployment reaches.

## A no-op restore is refused rather than performed

Restoring the bytes already on disk creates a pending edit that `RepoCommitsController#reconcile`
immediately drops as `:unchanged` — correctly, since it compares content against HEAD's blob. So the
maker clicks Restore, the page reloads, and the commit box shows nothing: indistinguishable from the
feature being broken, with no error and no log (§15).

`Files::RestoresController#create` compares the blob against `FileLayer.current.read` before writing
anything and answers "That version is already what is on disk." Removing the check does not break a
test that looks at bytes; it produces a button that appears to do nothing.

## Two identically-built repositories share commit oids

git content-addresses a commit: the oid is a hash of the tree, the parents, the message and both
identities, timestamps included. Two fixture repositories built the same way therefore have
**byte-identical commit oids**, so "an oid from another repository" is an oid this repository also
contains, `blob_at` answers from the repository it was handed, and the test that exists to stop a
cross-repository oid resolving passes while exercising nothing at all.

`GitRepoFixture#fixture_commit_time` derives its base from the repository's NAME for this reason and
no other; it reads like arbitrary fixture noise and is the only thing making those repositories
distinct. `history_test.rb`'s "an oid from another repository is refused" asserts the two head oids
DIFFER before asserting the refusal — the non-vacuity assertion §14e asks for.

## `Rugged::SORT_DATE` does not order commits within one second

git stores a commit time to whole seconds. A builder stamping `Time.now` on every commit gives them
all the same second, and libgit2 breaks that tie in an order it does not specify. Any "newest first" assertion over such a fixture is luck
rather than a test, and it can flip on a library upgrade with no code change.

`fixture_commit_time` gives a fixed, DISTINCT second per commit — the same mistake as §15's `.to_i`
trap, treating a whole-second timestamp as though it distinguished things.

It is a separate rule from the walker's explicit `walker.sorting(Rugged::SORT_DATE)`, and both are
needed: the sorting call fixes what libgit2 leaves unspecified BETWEEN seconds, and the fixture
fixes what remains unspecified WITHIN one.

## `Git::History.new` dereferences the port, so `refusal` is checked strictly before it

The constructor reads `local_repo.rugged`, which resolves `workdir` through the port's
`absolute_path` — and `FileLayer::Share` is the ONLY adapter that defines one. Constructing the
walker before asking `LocalRepo#refusal` is therefore a `NoMethodError` **500** on s3 and
chunk_remote, where the intended answer is a refusal sentence.

This is reachable: `chunk_remote` mirrors a repository's `.git` directory into the catalog (§14b),
so `Library::WorkingTree#root_for` answers a non-nil root there and the file page asks for history.
`LocalRepo#refusal` asks `local_worktree?` FIRST and returns before touching `workdir`, which is what
makes it safe as the first line — and is also why the extra capability check in
`Files::RestoresController#create` is about the SENTENCE the maker reads and not about safety.

Both callers, `FileHistory#open_history` and `Files::RestoresController#create`, have the check
strictly above the construction; a third must keep that order. The failure appears only on the s3
and chunk_remote legs, which is why `repo_history_flow_test.rb`'s backend cases assert those legs'
answers rather than skipping (§14e) — a skip would report success over the only two backends that
can reach the bug.

## Only the tinkerex-edited group is checked on load

**This is a safety property deliberately reduced, and the checkbox is what is left of it.** The
staging panel offers the maker's other uncommitted work, so the protection for it is now "not by
default, one deliberate click away". That reduction is not the thing to relitigate; which group
arrives CHECKED is.

`RepoCommitsController#show` builds three groups and only the first is checked: the reconciled
`repo_edits` rows, what tinkerex itself wrote. "Other changes" is unchecked and collapsed;
"OS clutter" is unchecked and labelled.

Pre-check either wider group and **the safe thing stops being what happens when a maker presses
Commit without reading**: one click commits `.DS_Store`, a half-finished experiment three folders
over, and whatever their editor left behind. The commit succeeds and nothing errors; it is simply not
the commit anyone asked for.

**Exactly one case in the request suite can see it**, `repo_edit_flow_test.rb`'s "only the
tinkerex-edited group is checked on load". Its two `assert_operator … :>=` lines are the non-vacuity
half (§14e), because with nothing offered in the other groups "none of them is checked" would be
true for the wrong reason. A "Select all" control is per-GROUP for the same reason and must never be
global: a global one commits clutter by accident, which is this rule undone through a different door.

**What the box draws and what the commit accepts are ONE value, computed once per request.**
`RepoCommitsController#reconcile` builds a `Staging`: three groups of `LocalRepo::Row`, each path's
row read once. The view renders its groups, and `#create` intersects the posted paths with
`Staging#offered_paths`, the committable rows of all three. Assembling that list a second time beside
the render is a second definition of "what the page offered", free to disagree (the commit then
answers "Nothing selected." for paths the page offered). `checked:` stays a literal in the view.
Guarded by "a ticked OS-clutter path commits" and by "the box and the commit each read a listed path
once", which counts the content reads per path across both actions.

## An unselected deleted path survives in the new tree, with HEAD's bytes

`CommitPaths#stage` answers a selected path that `#read_entry` found gone from the working tree with
`#remove` — "replaced with nothing" is what a maker who deleted the file in Finder is
asking for. **The danger is not dropping the entry you selected; it is dropping one you did not.**

That is `index.clear`'s shape one level down: right about the file it was asked about and wrong about
the one it wasn't, green on every bytes-oriented assertion. The tidier-looking spelling — walk HEAD's
tree once and remove everything absent from the workdir — silently deletes every path the maker has
moved, renamed or carried off somewhere else and did not select.

Two tests see it: `commit_paths_test.rb`'s "an UNSELECTED deleted path survives in the new tree with
HEAD's bytes" (a `walk_blobs` sweep over HEAD's tree turns it red and leaves the rest of that file
green) and `repo_edit_flow_test.rb`'s "a path from Other changes commits, and only it", through the
real request. Delete either and the mutation is invisible from that side. ("a file deleted after it
was read is committed, and git reports an unstaged deletion" guards the single read, not this
property.)

## `:deleted` and `:missing` are distinct, and conflating them is silent in both directions

| state | on disk | in HEAD | what it is | committable |
|---|---|---|---|---|
| `:deleted` | no | yes | a real deletion the maker may want to record | **yes** |
| `:missing` | no | no | a stale `repo_edits` row the box already drops | no |

`LocalRepo#row_for` asks `head_blob_for` before it labels; `Row#committable?` accepts `:deleted`;
`RepoCommitsController#reconcile` still drops `:missing`.

One `:missing` for both fails in whichever direction the collapse chose, and **neither direction
errors**: everything absent becomes `:missing` → a real deletion is never offered and cannot be
committed from the app at all; everything absent becomes `:deleted` → every stale row becomes a
committable deletion of a file that was never there, and a maker who selects the lot commits
removals of paths HEAD does carry.

Two tests, because either alone passes one arm of the collapse: `local_repo_test.rb`'s "a path in
HEAD and gone from the worktree is deleted, and committable" and "a path in neither HEAD nor the
worktree is missing, and NOT committable".

## `.gitignore`d paths are never listed; OS clutter IS listed, unchecked and labelled

The two look like one rule about noise and are opposites.

**`.gitignore`d is dropped in `LocalRepo#full_status`, not in the view.** git will not carry such a
path without `-f`, so offering it is offering something that cannot happen — the row would be a
checkbox whose only possible outcome is a refusal the maker cannot see coming.

**OS clutter goes the other way.** This app refuses to CREATE `.DS_Store` at every door
(`Library::ReservedNames`) and drops it from the catalog (`Library::OsClutter`), but hiding it from
a **staging** surface is worse than hiding it from a browse surface: `git status` in the terminal
still shows it, and a panel that disagrees with `git status` is a lie about the repository — the
same lie this file refuses in the capped walk's `stopped` and in `truncated_count` below. It is
shown, unchecked, and labelled with the app's own opinion ("tinkerex never creates these"), which
informs without overriding.

Hide it and the maker's terminal reports a dirty tree the panel calls clean, with no way to act on
it from the app. Offer it checked and the rule above (only the tinkerex-edited group is checked) is
gone. Guarded by "the box shows three groups with the right membership", which asserts both
directions in one pass — `.DS_Store` present under `clutter` and absent from `other`, `secret.log`
present in **no** group.

## `#full_status` is capped, sorted before the cap, and `truncated_count` reaches the view

Every row costs a content comparison against HEAD's blob ("Compare content against HEAD's blob,
never a stat", above), which over CIFS is a round trip per object, and a repository can carry
thousands of dirty paths. So `DEFAULT_STATUS_LIMIT` is 500 and both halves of the cap are
load-bearing:

- **`truncated_count` reaches the view.** A truncated list that does not say so is the same lie as a
  capped walk reporting "no history", and worse here, because the maker's conclusion is not
  "there is more to see" but "the app has seen everything, so the rest of my tree must be clean."
- **`paths.sort!` runs BEFORE `first(limit)`.** `Rugged::Repository#status` promises no order, so an
  unsorted cap keeps an arbitrary subset and two renders of one repository can offer different
  files — a difference nothing reports and no test asserting a COUNT can see.

Pinned by `local_repo_test.rb`'s "full_status is capped and says how many it did not list" and the
flow test's "a truncated list says how many paths it did not show", whose fixture writes
`DEFAULT_STATUS_LIMIT + 1` files. A fixture at or below the cap makes both vacuous.

**`LocalRepo#other_dirty_count` has no production caller.** It is still exercised by "other dirty
paths are counted, not returned", and a comment in `local_repo.rb` cites it BY NAME for the fact that
`Rugged::Repository#status` takes a block and returns no enumerator. Removing the method is fine;
**move the citation in the same commit, or keep the method** — a comment naming something that no
longer exists reads as a guarantee.

## `Library::OsClutter` is macOS-only on purpose, so `Thumbs.db` is the WRONG probe

The clutter group partitions on `Library::OsClutter.ignore?` and never on a list of names (§14b:
that predicate is composed once and copied nowhere, because the observers and the write guards must
not drift). A test that means to prove WHICH of the two is in use needs a name the literal misses
and the predicate catches — and the obvious pick is not one:

```ruby
Library::OsClutter.ignore?("Thumbs.db")      # => false
Library::OsClutter.ignore?("desktop.ini")    # => false
Library::OsClutter.ignore?("._sidecar.txt")  # => true
Library::OsClutter.ignore?("__MACOSX/a.stl") # => true
```

`NAMES` is macOS clutter and the constant says so: Windows clutter is deliberately absent, because
adding a name there is a real indexing-behaviour change AND a new write refusal, so it is a decision
to take explicitly rather than a net to widen. A `Thumbs.db` probe fails against CORRECT code — a red
that reads as the guard having found a bug.

Use `._sidecar.txt` (the `APPLE_DOUBLE_PREFIX` rule, which no `%w[.DS_Store]` literal covers) or a
nested `__MACOSX` segment (`ignore?` matches **any path segment**, not just the leaf, which is what
lets one predicate serve the observers and the write guards). "OS clutter is partitioned by the
shared predicate, not by a list of names" uses the first.

## Binary is decided by CONTENT, never by `FileAttachment.text?`

git's own rule, and the panel takes it: a NUL byte within the first 8 kB
(`Git::LocalRepo::BINARY_SNIFF_BYTES`). It is a field on the row, `LocalRepo::Row#binary`,
decided by `#row_for` from the bytes it has already read — never a separate pass that re-reads every
listed file and keeps a second path-keyed structure in step with the rows. The `.gitignore`d row is
the one exception and reads 8 kB of its own, because `#row_for` returns before reading that file in
full. Pinned at both edges of the window by `local_repo_test.rb`'s "a NUL in the first 8 kB marks a
row binary; text, and a NUL after 8 kB, do not".

**This is not the second-vocabulary mistake §14d warns about; it is a second AXIS.**
`FileAttachment.text?` answers a NAME question — "should the file page offer a source viewer" — off
an extension allowlist, and it **answers false for `.svg`**. A name-based answer prints "binary — no
diff" over every `.svg` design file: the panel refusing to diff the exact files it was built to let a
maker commit, while looking like it is working.

Adding `.svg` to `ROLE_BY_EXT` is still the fix for the FILE page (`files-preview.md`); it is not the
fix for this, and routing this question through that predicate re-couples two questions that merely
agree about most files. Guarded by "a binary path is committable and says so instead of mounting a
diff" — and **committable is half that assertion**: git commits a binary fine, so a change that
refuses one has broken more than the diff.

## `Rugged::Index#remove` raises, so `refresh_index` asks `index[rel]` first

On rugged 1.9.6:

```ruby
index["ghost.txt"]        # => nil
index.remove("ghost.txt") # => Rugged::IndexError: index does not contain ghost.txt at stage 0
```

`CommitPaths#refresh_index` therefore branches three ways on the entry `#read_entry` recorded — an
entry → `add`, `elsif index[rel]` → `remove`, else nothing. Drop the guard and a selected path in
neither the working tree nor HEAD (`:missing`, a stale row, harmless everywhere else in this class)
raises **after `Rugged::Commit.create` has written the commit and moved the ref**. The maker sees a
500, the commit landed anyway, and the index was never written — the worst position in the whole
write path, reached by a path that had nothing to contribute in the first place.

The TREE half of that same case is safe with no guard, for an unrelated reason
(`Tree::Builder#remove` answers false for a name it does not hold), so the index half has to be
argued separately rather than assumed to follow from it. "a selected path in neither the worktree
nor HEAD is a no-op, not an error" covers both.

## `Rugged::Tree::Builder` has no `#size`, so emptiness is read off the WRITTEN tree

Its instance methods in rugged 1.9.6 are exactly `<<`, `[]`, `clear`, `insert`, `reject!`, `remove`,
`write`. Asking a builder how many entries it now holds is a `NoMethodError`, so
`CommitPaths#remove` writes the sub-tree and asks the RESULT — `written.count.zero?` — then either
prunes the directory from its parent or re-inserts `written.oid`. The same `write` supplies the
decision and the oid, so nothing is written twice.

**A directory that lost its last entry is pruned, never re-inserted empty.** git has no empty
directories: re-inserting the emptied builder writes the empty-tree oid
(`4b825dc642cb6eb9a060e54bf8d69288fbee4904`) where a directory used to be — a commit git accepts and
no client can explain. Pinned by "a directory emptied by a deletion is pruned from its parent" and
"a nested deletion prunes only its own entry".

## Known imprecision: the `:ignored` label is inherited, and it is slightly wrong about git

**Not a rule — a recorded inaccuracy**, written down so the next reader recognises it instead of
half-fixing it in the one place it is most visible.

A TRACKED file that `.gitignore` also matches is a real state. git reports it modified (an ignore
rule has no say over a file already in the index), so it survives `full_status`'s `:ignored` filter;
`LocalRepo#row_for` then asks `path_ignored?` before it compares content and labels the row
`:ignored`, and the panel lists it disabled, "ignored by .gitignore". git disagrees:
`git status --short` reports ` M build.log`, and `git commit build.log -m …` commits it. The panel
refuses something git would do.

Listing it at all is deliberate — the terminal shows it, and the pending group lists a `.gitignore`d
path the same way, so dropping it here would give one condition two answers depending on which group
it landed in (§14a). The imprecision belongs to `#row_for` and errs toward REFUSING, which is the
safe direction. Correcting it means asking whether the path is TRACKED — a new question for
`#row_for`, changing the pending group too. Do that deliberately, in that one place, or leave it
alone; **do not fix it in the panel only**, which is how one condition acquires two answers.
`repo_edit_flow_test.rb`'s "a tracked path .gitignore also covers is listed disabled rather than
dropped" pins the behaviour, not its correctness.
