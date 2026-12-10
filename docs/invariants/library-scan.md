# The library scan

**Read this before touching** `app/models/library/` (`Scanner`, `S3Observer`, `Reconciler` and its
parts, `ReservedNames`, `RepoMetadata`, `OsClutter`, `BuildOutput`), `Library::ScanJob`, any web
door that mints a leaf name, `Node`'s tombstone and display scopes, `Preview`'s one-row rule and
`GeneratePreviewJob`, or `Share#absolute_path`.

Share and s3 index the library by polling the store: an observer lists what is there and one
shared `Reconciler` decides what changed. Code cites these rules as `§14b`.

- **`scannable` is not `!syncable?` and not `port_writable`.** It asks *"does this backend's
  catalog come from polling the store?"* (chunk_remote false — its tree is the changelog; share/s3
  true). `port_writable` asks which door *bytes* go in; the two agree on all three backends we
  have, but a notification-driven backend splits them, so the distinction must be **argued, not
  observed**. Both job gates (`ScanJob`, `TrashPurgeJob`) key on `scannable?` — keying on
  `is_a?(FileLayer::Share)` would answer false for S3 and **silently never index the library**.
- **The Reconciler is the reusable half; the Scanner is not.** A `Dir.children`/`lstat`/
  symlink walk is irreducibly filesystem-shaped, so S3 gets its own `S3Observer` over
  `list_objects_v2` and both feed the **same** `Reconciler` — the bugs live in the logic a second
  copy would duplicate.
- **The mass-deletion guard counts the POST-PAIRING tombstone set, never vanished paths** —
  a rename vanishes its old path, so the naive guard refuses the very reorganization the
  feature exists for. Pairing by `(content_hash, size)` is what makes **a rename keep its
  `node_id`, so project attachments survive a NAS reorganization** — the headline promise.
- **`Pathname#find` silently swallows `EACCES`** and drops the unreadable subtree — for a
  tombstoner that is a mass-deletion bug wearing a clean scan. Hence the hand-rolled walk +
  `unreadable_dirs`, which must be excluded from **both** sides of the guard's fraction *and*
  from `vanished_paths`. (`ignore_error: false` aborts the whole walk, order-dependently.)
- **THE SKIP-LIST BLIND SPOT.** Wherever the app moves bytes **into** a skipped region
  (`TRASH_PREFIX` `.trash`, root-anchored; `TEMP_PREFIX` `.maker-tmp-`, skipped at **any depth**)
  while leaving a live node pointing at the old path, it creates ghosts the Reconciler **can never
  pair** — pairing needs an *observation* as the partner, and a skipped path produces none. The
  tombstone then trips the mass-deletion guard, **refusing that scan and every scan after it,
  permanently**. Known instances: `write`'s temp file; `delete` on a directory; `write`/`move`
  accepting `.trash` as a destination (which also turns `.trash` into a file, breaking **every
  delete in the library**); and `Share#undelete` reconstructing its destination from a poisoned
  parent. A move is self-healing only when its **destination** is observable. **Assume every path
  that writes is exposed until you have checked it** (`observable!`).
- **`observable!` CANNOT COVER chunk_remote, SO THE DOOR DOES — `Library::ReservedNames.reserved?`.**
  On chunk_remote there **is no path through an adapter** (not `port_writable`), so a reserved name
  (`.DS_Store`, `.trash`, `.maker-tmp-x`) would become a live node there while share/s3 answer 422 —
  §14a's one-condition-two-answers, with the main deployment on the wrong side. **Every web door
  that mints a leaf name asks two questions in the same breath**: `Node.valid_leaf_name?` (syntax)
  then `ReservedNames.reserved?` (the library's own namespace) — `Tools::AddonsController#parse_files`,
  `LibraryFoldersController#create`, `Files::UploadsController#create`, `Files::TextFilesController#create`,
  `Files::RenamesController#update`, `Files::UnpacksController#create` (a model zip's folder). The
  upload door is `syncable`-gated, so **no cross-backend leg can catch a gap there** (a missing
  check once let a live node named `"../../escape.txt"` into the changelog). Three things not to
  undo: the predicate is the **UNION** of the two adapters' guards, because a door cannot know which
  backend is deployed and the intersection is the same divergence sign-flipped; it is **composed
  from `Scanner::TRASH_PREFIX`/`TEMP_PREFIX`/`OsClutter`, never a fourth copy of the strings**; and
  it is **NOT folded into `valid_leaf_name?`**, which `Node::Move#to` also calls on names that
  already exist — a macOS mount pushes `.DS_Store` nodes through finalize by design, so folding
  would make a population the product creates permanently unmovable.
- **A LISTING IS NOT A SNAPSHOT.** `list_objects_v2` paginates, and a failure on a late page is a
  **well-formed lie** that reads exactly like the user deleting most of their library. Unlike
  `unreadable_dirs`, which scopes a gap to a *subtree*, a page boundary is an arbitrary key range
  that scopes to nothing. **Complete-or-abort is the only honest answer** (`Scanner::UnsafeScan`).
  Two more it must not inherit by assumption: **dir-marker objects** (`cad/`, minted by the S3
  console) would become a phantom *file* node beside the real dir node; and **`valid_encoding?`
  does NOT transfer** — it asks about the string's *tag*, and an ASCII-8BIT string is always valid,
  so the naive port waves a `\xFF` key straight into `storage_path`. Filenames on a real NAS
  **are not guaranteed to be valid UTF-8**.
- **`Share#absolute_path` must never resolve a NULL `storage_path` to the library root** —
  `#download` would hand that **directory** to `send_file`, and `read`/`delete`/`move` escaped only
  by accident (EISDIR, EINVAL). `allow_root:` is **gone**, not switched off.
- **A `Preview` is ONE ROW PER `(user, node, kind)`, REPOINTED as content moves** (one per
  *version* leaks a row + blob on every save). Two consequences that are easy to undo by accident:
  **`GeneratePreviewJob` must compare-and-set** (`#commit_if_current`) — with one row, a slow render
  of v1 finishing after v2 would attach v1's bytes to a row claiming v2 and mark it ready, a wrong
  image shown as current; and **`POST /v1/previews` answers 422 for a superseded version** rather
  than repointing the live row backwards.
- **The scan must enqueue a thumbnail on BOTH the create/revive branch AND the in-place
  content change.** Previews resolve by `[node_id, content_token]`, so without the second a file
  re-saved in place (LightBurn, a slicer — the ordinary case on a NAS) strands its row on content
  that no longer exists and goes blank on every surface. **A scan cannot repair that backlog and
  should not try** (those nodes are `unchanged?` and correctly skipped); the sweep is
  `Previews::MissingBackfill` (`rake previews:backfill_missing`).
- **Reconciler cost stays linear in the library, apart from the one inherent case below.**
  "It is dwarfed by the hashing" is not a reason to skip an index: hashing is linear and a nested
  scan is quadratic, so it overtakes the hashing as the library grows. A no-op scan `pluck`s the compared columns instead of
  instantiating a live node per file, and `best_pairing` buckets candidates by `[hash, size]`.
  *Still inherent:* an all-byte-identical bucket costs O(N) per probe, because the deterministic
  tie-break must compare the old path against every identical candidate — removing that trades
  the no-lost-file guarantee for speed.
- **`.git` IS THE ONE SKIP THAT KEEPS ITS ENTRY, AND THE INVERSION IS LOAD-BEARING.**
  `Scanner::TRASH_PREFIX`, `TEMP_PREFIX` and `Library::OsClutter` skip the ENTRY, so no node ever
  exists. A repo's `.git` **directory node is observed and indexed**; only its CONTENTS are
  dropped. The marker is the evidence a directory IS a working tree — it is what
  `Project::Attacher`'s `:in_working_tree` asks the database for — and it exists on all three
  backends, since `chunk_remote` mirrors whatever the desktop client synced. Skip the marker too
  and the intake sweep goes back to filing a repo's root files away by category. Not a fifth
  skip-list wedge: a wedge needs a live node at a path no observation can pair, and the marker is
  observed. `Library::RepoMetadata` owns the one definition — `marker?` (leaf), `marker_prefix`
  (at-or-beneath, what the write guards refuse), `internal?` (strictly beneath, derived from
  `marker_prefix` so the two can never drift about which paths have a marker at all). The port
  refuses `.git` and everything under it as a write DESTINATION on both writable adapters, and
  `ReservedNames` refuses minting it at the doors — `OsClutter`'s law, which is why the write
  guards' contract needs a NEGATIVE case: with only refusals asserted, `rel.include?(".git")`
  passes every test while making `.gitignore` and `.github/**` unwritable.
- **`Node.outside_repo_metadata` hides the marker in BOTH `Library::Listing` scopes**, and it goes
  on `Flat#scope` and `InFolder#scope`, not the `.order` chain in `#page_rows` — `match_count` and
  `child_count` read the scope, so on the order chain the truncation banner counts rows never rendered.
