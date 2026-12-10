# The FileLayer adapters

**Read this before touching** `app/models/file_layer/` (the three adapters, `Subtree`,
`TrashMembership`, `S3::ObjectIdentity`, the `chunk_remote/` transport, provisioning and changelog
sync), `Library::Broadcast`, `lib/tinkerex/library_root.rb`, `LibraryBackendCheck` and its
initializer, `Library::TrashPurgeJob`, `FileDelivery#deliver_file`, the upload doors that drive
`begin_upload`/`finalize_upload`, or `Trash::RestoresController`.

What a CALLER of the port must know is in CLAUDE.md §14a: the three backends and their
capabilities, the gate before the call, the error classes, `stat_all`'s absent key, and the mirror
that only the recurring job refreshes. This file holds what binds INSIDE the port: how each
adapter deletes, restores, writes, identifies content and boots. Code cites these rules as `§14a`.

- **`ChunkRemote` ANSWERS the four metadata verbs over the wire and refuses only the BYTE write**,
  so callers never branch around the port for them. **`delete` on a directory must reach the
  server's CASCADING delete, never a per-node substitute** — the cascade's rules live in the sync
  repo's CLAUDE.md. **`write` still refuses, and must**: it takes an IO, and a server-side byte write
  would push bytes through Rails (§15).
- **A DIRECTORY DELETE CASCADES ON EVERY BACKEND: the tombstone reaches the whole subtree or it
  reaches nothing.** chunk_remote defers to the sync server's SubtreeDelete; **share** renames into
  `.trash` in one atomic call; **s3** copies-then-deletes per object, capped at
  `S3::DIR_DELETE_MAX_OBJECTS` and refusing above it, writing the catalog **only once the bucket
  agrees** (a delete failing *after* a tombstone leaves an unclaimed key that mints a new `node_id`
  and orphans every attachment, silently). Both writable adapters walk `FileLayer::Subtree` **by the
  parent edge, never a `storage_path` prefix** (a moved child's path is stale until a scan pairs
  it), and tombstone only its LIVE rows. `undelete`'s orphan refusal (below) discriminates on
  **`trash_root_node_id`**, not on `deleted:`: a SCAN tombstone records no entry and restoring into
  one is self-healing, so `parent&.deleted?` breaks it. **Do not bring back a `dir_deletable`
  capability** — a capability earns its place by **varying** across backends, and this one does not.
- **`begin_upload`/`put_chunk`/`finalize_upload` are port verbs, and NONE of the three is the
  byte-taking `write` above.** The port never holds a byte: `begin_upload` returns presigned PUT
  URLs for whichever chunks the store is missing, and the caller PUTs straight to object storage —
  except `Addons::LibraryOutput`, which generates bytes server-side and has no client to presign
  for, so it calls the port's own `put_chunk`; `finalize_upload` records the version. That keeps
  §15 true for a chunk_remote upload. **`put_chunk` must stay a PORT VERB, never a shared call into
  chunk-store internals**: only the adapter knows how to put a chunk, and a shared call is a
  `NameError` on chunk_remote, where no engine is loaded — every addon save there raises. The maker
  layer names **zero** chunk-internals references (§14c).
- **No port verb takes `device:` or `broadcast:`, and no upload mints a `devices` row** (enrolment
  alone does, §8). The sync server attributes a commit to the device its bearer token names and
  nudges the user's devices on EVERY commit, mutation and restore — an addon save's included — so
  no caller here can forget a nudge or opt out of one. The adapter contract refuses both keywords.
- **AN ORPHANED RESTORE IS REFUSED ON EVERY BACKEND, NEVER REPARENTED TO THE LIBRARY ROOT.** Since
  `delete` cascades a whole directory in one call, restoring a CHILD before its PARENT is the
  **mainline** case, and reparenting permanently scatters that folder's contents to the root.
  **A refusal is recoverable — restore the folder, then the file; a scatter is not.**
  `FileLayer::ChunkRemote` posts no `to_root` and takes the sync server's strict default, so the
  409 reaches `Transport#interpret` as `UnsupportedOperation` with a message naming the ACTION
  ("restore the folder first"). Pinned unconditionally by the shared mutation contract
  (`adapter_mutation_contract.rb`). Why the sync server's trash keeps a caller-supplied `to_root:`
  is that repo's rule. **The web `Trash::RestoresController` chooses the refusal on the user's
  behalf** because a browser Restore click has no prompt to offer.
- **`Library::Broadcast.batch` HAS TWO ANSWERS, SPLIT ON "IS THERE A CHANGELOG TO COALESCE
  AGAINST".** Share and s3 get a bare `yield` — no changelog, nothing to coalesce. `chunk_remote`
  has a changelog over HTTP, and unbatched, an eager `Project::Intake` sweep pays one changelog PULL
  per mutation. `FileLayer::ChunkRemote#batch` coalesces in a `Thread.current` frame, **never an
  ivar on `self`**: one adapter instance is shared across every Puma thread, so per-batch state on
  the object leaks one request's batch into another's unrelated mutation. Its `ensure` pulls
  exactly once on ANY exit, because every move that ran before an exception has already committed
  on the SERVER. **`mkdir` IS DELIBERATELY NOT DEFERRED and must not be made "uniform" with `move`**
  — `Library::Folder#ensure_segment` reads the mirror row back in the SAME call that creates it, so
  deferring turns an ordinary new category folder into `ActiveRecord::RecordNotFound`.
  `delete`/`undelete`/`finalize_upload` keep their unconditional `refresh!` for the same reason.
  **`move` alone has no such reader** — `Node::Move#apply_move` treats the RELOAD as the return
  value — which is what makes deferring safe there and only there.
- **`ChunkRemote#transport` IS PER-USER AND HOLDS NO CACHE AT ALL — NOT AN IVAR, AND NOT
  `Thread.current` EITHER** (unlike `#batch` above). `FileLayer.current` memoizes ONE adapter for the
  whole process, so an ivar memo is PROCESS-WIDE STATE: `@transport ||=` hands every other user the
  first caller's token until restart, and `transport_isolation_test.rb` reproduces that leak.
  `Thread.current` is worse, not merely unnecessary: **Puma REUSES threads across unrelated
  requests**, so a thread-cached transport serves a LATER user the FIRST user's token, and a
  since-rotated one forever — and `Transport.new` opens no connection, so there is nothing to save.
  The ONE exception is the constructor-injected `transport:` (checked first, returned
  unconditionally) — a test's explicit "give every caller this object", not a cache. **The
  mutation-check is "put `@transport ||=` back", never "add a different kind of cache": anything
  keyed on less than the user is the shape of the bug.** Lazy provisioning under concurrency: the
  record (§11).
- **`S3` is the one backend where `presignable` is TRUE and `versioned` is FALSE** — that
  combination is its point. §15 (bytes out of Rails) **survives** there (a bucket has a URL
  signer); §5 (keep versions) does **not**. The other two agree (chunk_remote true/true, share
  false/false), so S3 is the counterexample that forbids collapsing one into the other.
- **`send_file` + `x_sendfile_header` is the whole X-Accel story — there is no nginx here.**
  Deployment is kamal-proxy (Go) and `x_sendfile_header` is **nil**, so `Rack::Sendfile`
  no-ops and `Rack::Files` is the only branch that runs. The knob stays **commented** in
  `production.rb`: enabling it would **silently serve empty bodies** for every share download.
- **`Delivery`'s three variants are three MECHANISMS** — `Redirect` (s3), `SendFile` (share),
  `Stream` (chunk_remote) — consumed only in **`FileDelivery#deliver_file`**, never a built path.
  `disposition:` is **required**: nil reads as **inline**, silently, on S3 only, signed into the URL.
- **THE TWO TOMBSTONE KINDS — the thing most likely to get "simplified" away.** A **scan**
  tombstone **keeps** `storage_path`; a **trash** tombstone **NULLs it**, names its entry in
  `trash_root_node_id` (the suites assert the two spellings agree on every row), and is revivable
  only by `undelete`. Collapse them and `Reconciler#create_or_revive!` hands a **new, unrelated
  file the trashed node's `node_id`** — with every attachment, BOM link and tag — while the old
  bytes await an `undelete` that then collides. Silent.
- **Trash layout `.trash/<root id>/<root name>/<path beneath>` on share and s3 alike** — keyed by
  node_id, so same-named deletes never collide — and **MEMBERSHIP is `trash_root_node_id`, never
  existence at a rebuilt key**: a restore revives only its own members, and re-roots any it leaves behind.
- **`undelete` is a FOURTH port verb.** "Undelete is just a move back" is *precluded*:
  `move` starts with `live_node!` (a tombstone isn't live) and resolves via `storage_path`,
  which is NULL — it would rename the library root.
- **Order is load-bearing both ways:** `delete` is **move-then-tombstone** (the reverse
  fails *silently* — the next scan resurrects it); `undelete` is **move-then-revive**.
  `EXDEV` → `FetchError`, **never** a copy+delete fallback.
- **Share's `move` ALLOWS directories; s3's refuses them** (no directory, no rename: a dir node's
  key doesn't exist). A moved dir leaves the bytes observable **at an observable destination**, so
  pairing rescues the children — that qualifier is load-bearing (see §14b).
- **`LIBRARY_TRASH_DAYS`** default **30**; **`0` = keep forever, NOT purge everything**
  (`0.days.ago` is *now*, so the obvious implementation deletes the lot). Purges by
  entry-dir mtime, never touches the row, and **empties `.trash` but never removes `.trash`
  itself** (an empty root reads as unmounted → would flip `undelete`'s error class).
- **The boot guard touch-probes for writability; `File.writable?` is NOT the check** — it tests POSIX
  mode bits, not effective access, and is wrong under exactly the NFS/SMB ACLs this backend targets.
  It must run in **`after_initialize`**: app constants aren't autoloadable while initializers run, so
  earlier it raises `uninitialized constant Library` and **takes the boot down while every test stays
  green** (test env skips it). **The S3 boot guard does NO NETWORK** — a boot depending on a
  third party turns a blip into a crash loop. Config *presence* is what boot can honestly check.
- **THE SHARE ROOT IS THE MOUNT PLUS A STORED RELATIVE CHOICE (`Tinkerex::LibraryRoot`).** The mount
  is probed at boot, the choice at selection; changing the choice is a scan under the mass-deletion
  guard, and only an explicit reset (`Library::Reset`) wipes the catalog, which never touches disk.
  **The choice is read per request and per job (`Current`), NEVER memoised per process**: the in-Puma
  job supervisor FORKS its workers, so a process-wide memo leaves every one on the old folder.
- **ONE READING OF `LIBRARY_BACKEND`: `LibraryBackendCheck.configured` answers nil (unset or blank),
  a `NAMES` member, or `UnknownBackend` (a typo, `S3`, a stray space, the retired `chunk`) — rejected,
  never normalised.** The boot (`boot!`, the initializer's ONE call, pinned statically: the test env
  skips it) and the factory (`configured || "share"`) both consume it, and `check!` takes the name
  with NO default — a default lets an unknown value boot and then 500 EVERY response, `/up` included
  (the CSP `connect_src` lambda resolves `FileLayer.current` each time). **Unset is a state, not a
  default:** development boots (refusing it breaks an unconfigured dev box one step earlier),
  production refuses (precompile's `SECRET_KEY_BASE_DUMMY` exempt). `UnknownBackend` is an
  `ArgumentError`, never an `Error`: `Library::RepoMetadataPurge` declines with a `reason` on
  `LibraryBackendCheck::Error` alone, never `KeyError`, never around the sweep.
  `ACTIVE_RECORD_ENCRYPTION_*` ENV keys apply ONLY WHEN PRESENT (a nil splats over the credential).
  `docs/INSTALL.md` is the env reference a stranger installs from, kept complete by
  `test/install_docs_test.rb`; `RAILS_MASTER_KEY` is never theirs.
- **`write(..., replace: true)` IS AN OPT-IN BESIDE THE CLOBBER REFUSAL, NOT A RELAXATION OF IT.** The
  refusal stays the default on both writable adapters; `replace:` is for a door that has just asked a
  user "this would replace `design/x.svg` — overwrite?" and been told yes. **It MUST reuse the
  existing node**: a replace written as delete-then-create passes any bytes-oriented test while
  orphaning every attachment, BOM link and tag, with nothing logged. Pinned in
  `adapter_write_contract.rb`: **`node_id` survives**, not merely the content. **The two adapters
  resolve "the file being replaced" DIFFERENTLY and must keep doing so** — the port asks by
  `storage_path`, chunk_remote's `LibraryOutput#existing_at` asks by `(parent, name)` because
  chunk_remote nodes have no `storage_path`. A test fixture built with `nodes.create!` has a NULL
  `storage_path`, which cannot exist on share/s3: the lookup misses, a second node is created, and
  the leg splits chunk-green / share-red. **A replace may also NAME what it replaces: `expect_token:`
  is compared against the STORE (content AND existence), not the catalog, raising
  `FileLayer::StaleContent < UnsupportedOperation` with nothing written**; nil means no check.
- **THE IDENTITY LADDER** (`FileLayer::S3::ObjectIdentity`). One namespaced value answers two
  questions: `content_token` need only be an opaque content-*state* token, but `content_hash` must
  be content-*determined* for move-pairing — and **a multipart ETag is not**. Ladder: **`sha256:`**
  (FULL_OBJECT only — a COMPOSITE sha256 is a checksum-of-checksums, so the *type* is required) →
  **`md5:`** (a **32-hex** single-part ETag, not merely "dash-free") → **`etag:`** (moves degrade
  to delete+create — a *missed* rename, never a *wrong* pairing). **TOTAL by construction, never
  nil NOR BLANK**: `Reconciler#plan_moves` **drops** a nil-hash observation (never indexed, no log)
  and one `etag: ` pairs strangers, so a blank ETag (quoted `""` or `" "` too) raises `BlankEtag`,
  and **only `for_reported` maps it to nil**: `move`/`restored_stat` keep the old value (the bytes
  already moved), `write` refuses (`FetchError`), the observer's raise refuses the scan (a dropped
  key tombstones its row). **Quotes come off in exactly ONE place** (S3 quotes every ETag in list,
  head *and* put). Blind spot: an **SSE-KMS** object's 32-hex ETag is *not* its md5, so the rung-3
  warning reads **zero while no move pairs at all**.
- **`LIBRARY_S3_HEAD_FOR_CHECKSUM` is NOT implemented — do not document it as working.** An observer
  cannot know what is new (the Reconciler does), so a HEAD there is per-object-per-**scan** — billed
  on every scan, not once. So the **`sha256:` rung is unreachable from any production path**.
  Download-and-hash is rejected on §1's own terms: a full billed egress to index a library the user
  already has.
- **LANDMINE — copy → delete → TOMBSTONE.** "Tombstone only after the copy confirms" is
  necessary but **not sufficient**: if the **delete** fails after a tombstone, the next scan
  finds an unclaimed key with **no tombstone to revive by path** → a **new `node_id`** →
  **every attachment orphaned**, by a scan that did nothing wrong, with no error anywhere.
  (`undelete` is the same landmine: copy → revive → sweep the trash copy best-effort, last.)
- **`key_for` REJECTS, never normalizes** — `expand_path` would turn `a/../b` into a *valid*
  key and silently read the wrong object. We sign **path-style** URLs, so a `..` segment
  lands in the URL path and any normalizing proxy resolves it out of our bucket.
- **`S3#write` has NO temp-and-rename, and that ABSENCE is deliberate** — do not "restore" the step
  from `Share#write`. Share renames because a half-written file is *visible* the whole time;
  **put_object is atomic**, so a temp key would only add a second, unobservable ghost. Clobber is
  refused, but it is a `head`-then-`put` **CHECK, NOT A LOCK** (TOCTOU; S3 has no portable
  conditional put). `put_object`'s response carries no `last_modified` → **two billed HEADs per write**.
- **`Share#write` stamps mtime from the file's own stat, not the clock** — the scan compares
  against it.
