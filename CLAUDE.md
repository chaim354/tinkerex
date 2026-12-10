# CLAUDE.md

Project context and architecture for an AI coding agent (Claude Code) and human
developers. The product is **Tinkerex** (an earlier working name, "Maker Server", survives in old docs).

> **How this file is scoped.** It holds what is *permanently* true about **this repo — the maker
> app**: architecture, the data model, and the **invariants a future editor must not undo** (§14).
> It does **not** narrate finished work — every arc lives in **the record (§11)**, which is
> canonical. This file is loaded into an agent's context on *every* session, so length here is a
> tax on every future task, and a rule buried in history is a rule nobody reads.
>
> **It also holds only what MOST tasks need.** An invariant that binds one area lives in
> **`docs/invariants/<area>.md`** with a stub under its §14 anchor naming the paths that trigger
> it. Those files are not optional: **read the pointed-at file before touching the paths its stub
> names.** `test/docs_hygiene_test.rb` fails if a stub loses its file or this file outgrows its ceiling.
>
> **It also does not describe the sibling repos.** How the changelog is built, how commits are
> sequenced, how chunks are refcounted, or how a mount adapter works belongs in their own
> CLAUDE.md (§3). If you need the other half, you are probably in the wrong repo; check §3 before
> adding it back.
>
> **Do not renumber the sections.** Code comments cite them by number
> (`grep -rhoE "§[0-9]+[a-j]?" app/ lib/ | sort | uniq -c | sort -rn` measures it). The same applies
> to §12's item numbers, cited as `§12.7`, `§12.12`, "§12 item 11" — which is why a CLOSED item
> keeps its slot. **A section that MOVES keeps its anchor here** as a stub pointing into
> `docs/invariants/`, so every existing citation still resolves.

---

## 1. What we're building

A self-hostable server + client for managing a maker's working life:

- **Files** — 3D files (STL, 3MF, OBJ), CAD (STEP/IGES, native Fusion/FreeCAD/
  SolidWorks), LightBurn (`.lbrn2`), with versioning and in-browser preview.
- **Inventory** — materials/components on hand, quantities, locations, suppliers.
- **Projects** — hardware + firmware + software, with tasks, a build log, attached
  files, and a BOM that links to inventory.

Two deployment modes:
1. **Self-hosted** — runs on the user's own box (e.g. Unraid).
2. **Managed (SaaS)** — we host it; we monetize hosting.

Commercial product, **open source under Apache-2.0** (`LICENSE`).
**Dependencies: permissive only (MIT/Apache/BSD)** — avoid copyleft (GPL/AGPL) in anything we
depend on or ship (see §9).

---

## 2. Core architecture — the maker app and its library

**This repo is a Rails 8 web app.** It owns projects, inventory, the model library, previews, the
`/tools` addon gallery, and the `v1/*` API. It does **not** own file sync.

Where the bytes live is chosen per deployment by **`LIBRARY_BACKEND`**, behind one port
(`app/models/file_layer/` — §14a):

| value | bytes live in | catalog comes from |
|---|---|---|
| `share` | a mounted directory (NAS over SMB/NFS) | polling the store (`Library::Scanner`) |
| `s3` | the user's own S3-compatible bucket | polling the store (`Library::S3Observer`) |
| `chunk_remote` | a **standalone sync server** reached over HTTP | a locally-mirrored `nodes` table |

**`chunk` — the embedded engine — is REFUSED, not aliased** (§12.12).

**The one architectural idea worth carrying in your head** is why `chunk_remote` mirrors instead
of asking: a remote-mounted filesystem does not work over the WAN (synchronous metadata
round-trips, ~1 s/file, `docs/reference/roads-not-taken.md`). So metadata reads answer from a
**local** table and the WAN is never in the metadata path. **That is a rule, not a description:**
§14a forbids closing the resulting staleness with a synchronous pull in a read path. The mirror
is refreshed by this app's own writes and by one recurring job, and bounded staleness (~2 min) is
the accepted trade — the same trade `Library::ScanJob`'s poll already makes for share/s3.

The sync engine's own design — chunking, versions, the changelog, conflict records — is
**`chaim354/tinkerex-sync`'s** concern. The wire between us is specified in
`docs/sync-protocol.md` in `chaim354/tinkerex-sync`; the client half this app implements is §6.

---

## 3. Components

**In this repo:**

| Component | Path | Role |
|---|---|---|
| **server** | repo root (Rails 8) | The maker host: the models and web layer, the `v1/*` API, `User`/`Node`/`Device`, and the `FileLayer` factory. |
| **FileLayer port** | `app/models/file_layer/` | The seam between the maker layer and whatever holds the bytes, chosen by `LIBRARY_BACKEND`. All three adapters boot, index, write, deliver. Invariants: **§14a**. |
| **Library scan** | `app/models/library/` | Share/S3 indexing: `Scanner` + `S3Observer` **observe**, one shared `Reconciler` **decides**. Invariants: **§14b**. |
| **Addons (Tools)** | `app/models/addons/`, `app/controllers/tools/`, `sidecar/` | The `/tools` gallery + per-addon UI; output lands via one path (`Addons::LibraryOutput`). Two GPL sidecars, HTTP-only. Invariants: **§14c**. |
| **Project intake** | `app/models/project/intake.rb` | A project's library folder files itself. Invariants: **§14f**. |
| **MCP server** | `app/mcp/` | The token-authed MCP door; its tools call the models. Invariants: **§14d**. |
| **stl-thumbnailer** | `tools/stl-thumbnailer` | Pure-CPU (no GPU/OpenGL/Mesa) STL→PNG renderer, Rust (`euc`, Apache-2.0). Compiled into the Rails image at build time and exec'd off `PATH` by `Previews::Stl` — a **server-side** tool despite being Rust, which is why it lives here and not with the client crates. |

**Sibling repos — each has its own CLAUDE.md; do not re-document them here:**

| repo | role | how it reaches us |
|---|---|---|
| `chaim354/tinkerex-sync` | The chunk/version/changelog sync server: a Rust binary (`crates/tinkerex-sync` there). **Not a dependency of this repo** — no gem, `Sync::` is undefined in this process. | Runs as the **`sync` Kamal accessory** (`:<sha>-rust` images); this app talks to it over HTTP as a client (§6). Devices sync against it directly, never against this app. The Ruby image `ruby-4148fcd6…` stays in the registry as a historical artefact only, not a fallback. `bin/sync-server` builds and boots the binary. |
| `chaim354/tinkerex-client` | Rust crates (`fs-provider`, the per-OS mounts, `sync-client`, `sync-engine`) + the Tauri desktop app. | Syncs against the sync server. Clone as a sibling (`../tinkerex-client`) when you need it (§13). |

---

## 4. Tech stack (decided)

| Layer | Choice |
|---|---|
| Backend | **Rails 8** (Solid Queue/Cache wired and used; Solid Cable is configured but this app has NO cable endpoint — §14e) |
| Server DB | **Postgres** (managed) / **SQLite** (self-host) — same adapter-agnostic models |
| Object storage | **S3-compatible** — R2 (managed), SeaweedFS/MinIO/their S3 (self-host) |
| Library backend | **`share` / `s3` / `chunk_remote`** — see §2 |
| Preview | Server-side thumbnails (vipsthumbnail/pdfium/resvg subprocesses) + Three.js in the browser |
| Addon bundles | Served by the **`addons` Kamal accessory** (`chaim354/tinkerex-addons`) — publishing the bundle image IS the addon deploy; Rails is never rebuilt (§14c) |

Chunking, the desktop client and the mount adapters are `tinkerex-client`'s stack, not this
app's.

---

## 5. Data model

**This app's own tables** (Postgres managed / SQLite self-host, one adapter-agnostic codebase):

- **Maker layer** — `projects`, `project_blocks`, `models`, `items`, `inventory_items`,
  `inventory_transactions`, `boms`, `bom_lines`, `suppliers`, `locations`, `collections`,
  `collection_items`, `tags`, `taggings`, `tasks`, `build_log_entries`, `notes`, `sheets`,
  `calculations`, `print_runs`, `previews`, `file_attachments`, `file_links`, `filing_rules`,
  `pins`, `shelves`, `shelf_groups`, `stack_exclusions`, `releases`, `release_files`,
  `repo_edits`, `connections`, `settings`, `addon_states`, `addon_state_revisions`, `addon_files`.
- **Identity** — `users`, `user_identities`, `devices`.
- **The library catalog** — `nodes(node_id, parent, name, kind, current_version, deleted)`. On
  share/s3 the scan populates it; **on `chunk_remote` it is a MIRROR of the sync server's tree**
  and `remote_manifest_chunks` holds the manifests `FileLayer::ChunkRemote` reads.
- **`users.head_seq`** survives and is still written by `User#next_seq!` (and read by
  `V1::Devices::LoginsController`).

**THE EIGHT SYNC-ENGINE TABLES ARE GONE** — `versions`, `manifest_chunks`, `chunks`,
`changelog_entries`, `pending_commits`, `conflicts`, `file_locks`, `share_links` were dropped
(`DropRetiredSyncEngineTables`) and live in `tinkerex-sync`. **Do not reintroduce a model,
association or query naming any of them here** — `test/architecture_invariants_test.rb` asserts
zero such references, including the bare `has_many` spellings (`user.versions`, `user.chunks`, …),
because a `user.versions.find_by(...)` emits no constant token for a const-only check to catch.

**Two columns are NOT edges into `versions`:** `previews.version_id` and
`file_attachments.version_id` hold a backend-polymorphic **`content_token`** — a version UUID on
chunk_remote, a **content hash** on share/s3.

Versioning is native only on `chunk_remote`, where it is the sync server's. **Share and s3 are
current-state only** — a deliberate departure, §14a.

---

## 6. Talking to the sync server (`chunk_remote` only)

`docs/sync-protocol.md` in `chaim354/tinkerex-sync` is the normative wire spec. **This app
implements the CLIENT half and serves none of it** — `/v1/changes`, `/v1/tree`, `/v1/commit`,
`/v1/chunks/*`, `/v1/conflicts`, `/v1/locks`, `/v1/trash`, `/v1/nodes` and `/v1/share_links` are
**not routed here** (§12.12). A desktop client syncs against `tinkerex-sync`, never against this app.

`FileLayer::ChunkRemote` (`app/models/file_layer/chunk_remote*`) calls exactly
eight endpoints: `/v1/tree`, `/v1/changes`, `/v1/commit`, `/v1/commit/:id/finalize`,
`/v1/chunks/download`, `/v1/nodes`, `/v1/trash/:id/restore`, and `/v1/admin/libraries`.

Three things about that client are invariants, all in §14a:
- **Reads answer from the local mirror**, refreshed by this app's own five write verbs plus
  `FileLayer::RemoteChangelogPullJob` — **never** by a pull in a read path.
- **The transport is per-user and holds no cache**, because `FileLayer.current` memoizes one
  adapter for the whole process.
- **`presignable` is FALSE** — this app cannot verify that a URL another server signed points
  off-box, so it streams.

What checks the wire is **`bin/ci test-chunk-remote`**, which boots the real `tinkerex-sync`
binary and runs the full suite against it, plus that repo's own conformance corpus.

---

## 7. Deployment

| | Managed | Self-host |
|---|---|---|
| Rails | cloud | user's box |
| DB | Postgres (Neon/RDS) | SQLite |
| Storage | R2 | their S3 (SeaweedFS/MinIO) |
| Tenancy | `user_id` scoping | single user |

Same models, same API, same client — only the hosts/creds differ. Switching DB is config-only
(the code is adapter-agnostic; tested on SQLite).

**A share/s3 deployment sets NO `STORAGE_BACKEND` and NO `CHUNK_*`** (§14a). **No code in this
repo reads `STORAGE_BACKEND` or any `CHUNK_*` storage knob**; those are the sync server's, set on
the `sync` accessory or in that repo's env. The one `CHUNK_*`-looking variable this app *does*
read is **`CHUNK_REMOTE_URL`**, which is just the sync server's address.

**Bare "deploy" means the three Unraid destinations — `chunk_remote` (the base), `share`, `s3`**;
a destination left out of bare "deploy" drifts. Deploy OVH only on explicit request.
`docs/guides/DEPLOY.md`.

---

## 8. Multi-tenancy & security

- **Tenant = user** (one library, the user's own devices). Isolation = ordinary Rails `user_id`
  scoping.
- **On `chunk_remote`, tenant = user holds on the sync server too.** Each maker user gets their
  OWN remote library, lazily on first library use: `users.sync_device_token` (encrypted, per-row)
  plus `FileLayer::ChunkRemote::Provisioning` (`POST /v1/admin/libraries`, gated by a distinct
  `SYNC_ADMIN_TOKEN` operator credential a device token can never satisfy). One process-wide token
  instead puts every maker user in the same remote library, able to see each other's files —
  `test/models/file_layer/chunk_remote/transport_isolation_test.rb` reproduces that leak if the
  shared memo returns. Why the fix is NOT thread-local caching either: §14a.
- **Bytes never flow through Rails** — control plane only (§15; the share backend is the one departure, §14a).
- **Registration creates a new account only** (no `find_or_create_by` takeover), and **it is CLOSED
  by default in production: the first account is the owner AND ADMIN, confirmed without mail, and
  `REGISTRATION=open` is REFUSED at boot on `share`/`s3`**, where every account indexes ONE library
  (`lib/tinkerex/registration.rb`). Admins add accounts at Settings → Users; the demo never manages
  (`User#can_manage_accounts?`). A device joins via **`POST /v1/devices/login`** (email + password →
  a 256-bit device token) or `POST /v1/devices` from an authenticated device. There are no pairing
  codes. Web auth is Rails 8 built-in with an OmniAuth seam; OIDC email verification is later.
- **Device tokens are 256-bit, SHA256-digested, expire after `DEVICE_IDLE_DAYS` (90) unused, and die
  on ANY password change** (one `User` callback on the column, so every door). The **only** v1 credential,
  so `devices` is ungated (§14a) and owned here. **No failed sign-in locks an account** (`Tinkerex::SignInThrottle`).
- **A DEVICE ENROLS THROUGH THE MAKER APP AND IS HANDED A SYNC-SERVER SIBLING TOKEN** minted with the
  user's own bootstrap token (`FileLayer::ChunkRemote::SyncGrant`) inside the login
  answer; its URL is **`SYNC_PUBLIC_URL`, the devices' door — never `CHUNK_REMOTE_URL`, the app's own
  alias** (different addresses on one box, on purpose). A dead sync server is a 503 with NO maker device minted.
- **`/v1/maker/<resource>` and a task owner sent as `"Maker::Item"` are still accepted**, because an
  installed desktop client cannot be upgraded in step with its server; refusing them breaks every
  client in the field. Remove both once a client release on the new `/v1/<resource>` paths has
  shipped. Tests: `test/integration/v1/legacy_maker_paths_test.rb`.
- **A demo account (`DEMO_ACCOUNT_EMAIL`) is signed in by one click, cannot change its credentials,
  publish, or enrol a device, and is destroyed and re-seeded nightly through the port; nothing of it
  exists unless the variable is set** (`lib/tinkerex/demo.rb`; OVH alone sets it, `deploy_hygiene_test`).

---

## 9. Licensing (don't relitigate)

- **Prefer permissive: MIT / Apache-2.0 / BSD.** Everything we use/ship is permissive (Rails MIT,
  SQLite PD, our crates Apache).
- **Avoid GPL/AGPL** in dependencies and shipped artifacts. SeaweedFS (Apache) is the self-host S3
  backend (not MinIO, which is AGPL). The FUSE-driver side of this rule belongs to
  `tinkerex-client` — drivers are user-installed, never bundled — and is recorded there.
- **GPL sidecars are invoked over HTTP, never linked** — and shipping them has its own three rules
  (§14c).

---

## 10. Repo layout

```
/                Rails 8 maker app (app/, config/, db/) + docs/ (incl. guides/DEPLOY.md)
/app/models      Records AND the domain objects behind them (no app/services); app/mcp holds
                 the MCP server.
/tools           SERVER-side renderers exec'd as subprocesses, never client code — which is why
                 they live here: stl-thumbnailer (Rust STL→PNG, Previews::Stl) and
                 gerber-svg (the pinned tracespace bundle under node, Previews::Gerber).
/sidecar         GPL services invoked over HTTP only: boxes (GPL-3.0), openscad (GPL-2.0)
/ops             Scripts that run ON the box, not in the app — backup-db.sh, installed by
                 bin/backup-cron-install. Only its destination table is gated; invariants in §14i.
/docs            INSTALL.md, addon-api-v1.md (linked by URL or by a sibling repo, so
                 they stay put); guides/ (DEPLOY, mcp, preview formats); reference/; README.md
/docs/invariants §14's AREA rules, one file per area (addons.md, measure-view.md, …), each
                 pointed at from a stub under its §14 anchor. NOT optional reading: read the file
                 before touching the paths its stub names. Guard: test/docs_hygiene_test.rb.
```

**There is no `/engines` and no `/client` here.** The sync engine lives in
`chaim354/tinkerex-sync` and the Rust crates in `chaim354/tinkerex-client`, and neither is a
*dependency* of this repo (§12.12). Clone them as siblings (`../tinkerex-sync`,
`../tinkerex-client`) when a §13 step needs them.

**Migrations are history and are never rewritten.** `db/migrate/` still creates the eight engine
tables, and a LATER migration drops them (`DropRetiredSyncEngineTables`): **adding a drop runs
forward everywhere, where rewriting history does not** — a rewrite invents timestamps that make
already-migrated databases fail with "table already exists," fixable only by hand-inserting
`schema_migrations` rows on every live database. **For the same reason, migrations before
`20261209200000_drop_maker_prefix` still address tables by their old `maker_` names**; a test that
runs one wraps the call in `before_the_rename` (`test/support/tables_before_the_rename.rb`), or the
migration meets tables it was not written for. `bin/backup-db` and `bin/restore-db` count whichever
spelling of a table a snapshot has, because they read boxes and archives from both sides of the rename.

> **Audits, fix logs, finished plans and specs, research and historical docs were deleted.**
> A comment that still cites one by path can read it with `git show 9c65d143:<path>`.
> The planning skills still write a feature's spec and plan under `docs/superpowers/`.

---

## 11. Status

**The canonical record is the self-hosted Kaneo at `http://kaneo.home`, project `tinkerex`**
— every completed arc as a closed `arc` issue, open work as open `open-work` issues, deploys as
`deploy` issues, and corrections as COMMENTS on the arc they correct. Read it with `bin/log search
"<query>"` / `bin/log show N`; write it with `bin/log` and nothing else (§13). Do not re-narrate it
here.

**THIS BASE URL IS DEFINED HERE AND NOWHERE ELSE.** Code comments cite a bare `tinkerex#N`, so the
instance can move without touching them. The record used to be `docs/STATUS.md` (arcs
`tinkerex#6`–`#115` were migrated from it in full); its text is in git history
(`git show <sha>:docs/STATUS.md`).

Where things stand: the full stack runs **on real hardware**. Rails is deployed via Kamal on an
Unraid VM, and all **three `LIBRARY_BACKEND` values are deployed live**. The maker web layer
(projects, model library, previews, `/tools` addons, 3D viewer, file
organization) is server-rendered Hotwire on the app's models. The desktop client mounts and syncs
on all three OSes against the sync server — that half's status lives in `tinkerex-client`.

---

## 12. What's open

**A FROZEN POINTER TABLE. The state lives in the record (§11); only the NUMBERS live here**, because
code cites `§12.7` and `§12 item 11` by number — 21 such citations in `app/ lib/ test/ config/`.
**Never renumber, and never add an item here** — new open work is `bin/log open`, which needs no
slot. A closed item keeps its row for the same reason it always did: the citation must resolve.

1. Real OAuth/OIDC email verification → `tinkerex#118`
2. At-rest chunk encryption → `tinkerex#119`
3. Sharing → `tinkerex#120`
4. Selective sync needs an app surface → `tinkerex#121`
5. Managed-Postgres at scale → `tinkerex#122`
6. Windows CI coverage is skipped, not passing (Linux landed 2026-08-31) → `tinkerex#123`
7. `SQLite3::BusyException` — the write path it needed left with the engine → `tinkerex#124` *(closed)*
8. `FilesController#index` render cost → `tinkerex#125`
9. No web UI for inventory, BOM, suppliers, locations, collections, tags → `tinkerex#126`
10. A device push DOES nudge project-folder filing → `tinkerex#127` *(closed)*
11. Project-scoped upload duplicate-check scope → `tinkerex#128`
12. Embedded `chunk` retired; the sync engine is not a dependency → `tinkerex#129` *(closed)*
13. The two pre-separation `/docs` files are dealt with → `tinkerex#130` *(closed)*

## 13. Build & run cheatsheet (for a fresh context)

```sh
# ALL local gates, one command (this is what CI runs, by name):
bin/ci                 # bin/ci --list for gate names; config/ci.rb is the single definition.
                       # 7 gates (6 under CI -- `setup` is local-only, bin/ci --list-ci):
                       #   setup style scan test test-s3 test-chunk-remote system
                       # THE THREE BACKEND LEGS ARE share / s3 / chunk_remote; bin/ci itself fails
                       # when their RUN counts differ (§15). `test` IS the share leg;
                       # `test-share` and `test-no-engine` are retired gate names.

# ONE gate needs a SIBLING CHECKOUT. `test-chunk-remote` drives this app against a real
# chaim354/tinkerex-sync server, whose Rust binary bin/sync-server builds with cargo and boots.
# A missing checkout fails loudly and names the clone command. It runs the FULL suite there,
# because there is no in-process chunk backend to carry that coverage:
gh repo clone chaim354/tinkerex-sync ../tinkerex-sync

# Server tests (SQLite; proves adapter-agnosticism)
bin/rails test
# The other two backend legs need their env or they DON'T look like a missing var --
# LibraryBackendCheck refuses to boot, which reads as a broken backend (see ci.yml verbatim):
LIBRARY_PATH=$(mktemp -d) LIBRARY_BACKEND=share bin/rails test
# The s3 leg additionally needs the five LIBRARY_S3_* stub knobs -- see ci.yml's test-s3-backend.

# Boot a local sync server (the Rust binary, built by cargo) on $SYNC_PORT, default 3002:
bin/sync-server prepare && bin/sync-server start

# SECRETS: no `export` before a deploy. `bin/secret VAR op://tinkerex/Item/field` resolves every
# credential (exported shell value wins, else 1Password) and backs each .kamal/secrets* file.
# ALWAYS preflight first -- kamal expands `$(...)` through Ruby BACKTICKS, which discard exit
# status, so an unreadable secret becomes an EMPTY one that deploys silently (§14g):
bin/secrets-preflight --all      # or: (omit) | s3 | share | ovh

# RECORDING WORK -- bin/log is the SINGLE write door onto the Kaneo at kaneo.home. MCP may READ
# it and never writes. Token via bin/secret (op://tinkerex/kaneo/credential); never `export`.
bin/log setup                    # create the labels, idempotently (safe to re-run)
bin/log arc --from-pr 261        # arc issue built from the merged PR body
bin/log open "<t>" | close N | deploy --image SHA | note N "<text>" | search "<q>" | show N | status
# EXIT CODES ARE LOAD-BEARING. 3 = unreachable, and a WRITE was spooled to $LOG_SPOOL_DIR (default
# tmp/log-pending/<branch>.md); a 502 counts as unreachable, there is NO auto-replay, and
# `bin/log status` exits 4 until you file it. 5 = a BUG in bin/log -- NOT spooled, do not proceed.
# It needs no gem, but an inherited RUBYOPT force-requiring bundler applies before its first line,
# so a caller inside a bundled process must clear those names, as test/log_cli_test.rb does (§14j).

# THE SYNC SERVER runs as a Kamal ACCESSORY, not a service -- that is what gives it the FIXED
# container name `tinkerex-sync`, the stable network alias this app puts in CHUNK_REMOTE_URL. A
# Kamal *service* gets a per-deploy `<name>-<sha>` name (`http://tinkerex-sync:3000` measured 000),
# and one named tinkerex-sync COLLIDES with this accessory's `service=` label -- one shape per box.
kamal accessory boot sync            # first time
kamal accessory reboot sync          # pick up a new :latest, or an env change

# THE SYNC SERVER IS A SECOND DATABASE ON THE BOX and the backup scripts know it as `sync`:
bin/backup-db sync                                   # ad-hoc, to this Mac
bin/restore-db sync <archive> --into rehearsal --yes # throwaway volume, live untouched
bin/backup-status                                    # all four destinations
```

**Working on the sync engine or the desktop client?** You are in the wrong repo — there is
nothing to edit here, and neither is a dependency of this one (no gem, no `Gemfile.lock` pin, no
`bundle update` step, no cross-repo schema guard). What couples them is the **wire**, checked by
`bin/ci test-chunk-remote` here and by each sibling's own suite.

```sh
gh repo clone chaim354/tinkerex-sync   ../tinkerex-sync     # then: cargo test && bin/conformance
gh repo clone chaim354/tinkerex-client ../tinkerex-client   # its CLAUDE.md has the cargo/mount cheatsheet
```

**No CI leg here reaches into `tinkerex-client`**; sync↔client suites belong to the siblings
(`nightly.yml` and `client-contract.yml` were deleted from this repo).
**`ci.yml` is the only workflow**: `preflight` plus one job per gate, each invoking `bin/ci <gate>`.
This repo's half of the wire contract is `bin/ci test-chunk-remote`.

**Env gotchas in this build box:** no local Postgres/libpq (dev and test run SQLite); macOS keeps
making `" 2"`-suffixed duplicates in the repo, which can break a build: `find . -name '* 2.*' -not -path './db/seeds/*' -delete` (the demo seed holds real files named that way, e.g. `catan/laser/game box 2.lbrn2`).

## 14. Invariants and hard-won learnings (don't relitigate)

> The condensed **abandoned/superseded approaches** (remote mount, JuiceFS data plane,
> Cloudflare-native sync, WinFsp-as-default, last-writer-wins, the `mtime=now` hack, FSKit)
> — *what was considered → why rejected → current approach* — live in
> **`docs/reference/roads-not-taken.md`**. Read it before reviving any of them.

Each line below cost a real bug **in this repo**; the record (§11) has the full story. Invariants
belonging to the sync engine or the desktop client live in those repos' own CLAUDE.md (§3, §14j).

**Eight subsections live in `docs/invariants/` and are stubs here** — 14c (addons), 14f (project
intake), 14g (deploy secrets), 14h (Measure), 14i (backup), 14k (the model catalog), 14l (git
editing), 14m (the design system). Each binds hard inside its own subsystem and not at all
outside it. **Read the file before touching the paths its stub names.** Anything below that binds
on only one area belongs there too, with a stub here.

### 14a. The FileLayer port

- **`LIBRARY_BACKEND=chunk_remote|share|s3`, chosen per DEPLOYMENT, not per user — and `chunk` is
  REFUSED, not aliased** (§12.12). `FileLayer.build` raises `ArgumentError` on `chunk` rather than
  serving chunk_remote: substituting a backend would hand a misconfigured deployment an empty
  library that reads as data loss. **The default is `share`**, the only hermetic backend; every
  Kamal destination sets `LIBRARY_BACKEND` explicitly. `chunk_remote` is the maker app as a SYNC
  CLIENT: reads answer from a locally-mirrored `nodes`, writes go over the v1 API, the engine is not
  in the process. Capabilities `versioned`/`syncable` true, **`presignable` FALSE** — it cannot
  verify that a URL another server signed points off-box, so it streams. All three adapters answer
  the reads (`stat`/`stat_all`/`read`/`download`/`trashed`) and the metadata writes
  (`mkdir`/`move`/`delete`/`undelete`). Only the BYTE write (`write`) is **Share + S3 only**:
  chunk_remote's upload is the two-phase `begin_upload`/`finalize_upload` pair, never `write`.
- **A share/s3 deployment sets NO `STORAGE_BACKEND` and NO `CHUNK_*`.** Resolving a chunk store on
  a v1 request once made a share deployment's **entire v1 API answer 500** (`KeyError: CHUNK_BUCKET`),
  login included, and every gated endpoint answered 500 instead of 501, while the suite stayed green: the gating tests set `FileLayer.current` and never
  touched `STORAGE_BACKEND`.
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
- **THE LOCAL MIRROR IS DELIBERATELY STALE BETWEEN PULLS, AND ONLY THE RECURRING JOB MAY CLOSE
  THAT GAP — NEVER A READ PATH.** `FileLayer::ChunkRemote#refresh!` fires on this app's own five
  writes — `mkdir`/`move`/`delete`/`undelete`/`finalize_upload` — and `ChangelogSync`'s only OTHER
  caller in `app/`, `lib/` or `config/` is `FileLayer::RemoteChangelogPullJob`, a per-user recurring
  pull (`config/recurring.yml`, every 2 minutes). A node another device creates is invisible to the
  maker UI until one of those fires. The job is gated to `chunk_remote` by a CLASS check rather than
  a `Capabilities` member: `syncable` cannot tell "this `nodes` table mirrors a REMOTE changelog"
  from "the engine shares this app's database", and a future syncable backend faces the same
  ambiguity. **Do not "fix" staleness with a synchronous pull in `FilesController#index` or any other
  read** — that is the WAN-in-the-metadata-path §2 forbids, paid per request, and the journey suite
  pins AGAINST it (a plain read asserted NOT to see a server-side node). Bounded staleness (~2 min)
  is the trade, the same one `Library::ScanJob`'s poll makes for share/s3.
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
- **`port_writable` IS NOT "accepts uploads"** — the single most-misread name here. It
  answers *which upload flow the UI drives*: true → POST bytes to the port (share, s3);
  false → drive the port's own `begin_upload`/`finalize_upload` presigned flow (chunk_remote).
  `chunk_remote` accepts uploads all day, so the "can this deployment take uploads" reading
  **hides the upload button in the product's main deployment**. It is also not `!syncable?` and
  not `scannable`; the full argument is at `app/models/file_layer/capabilities.rb`.
- **The 501 is a capability gate BEFORE the call, never a `rescue NotImplementedError`.**
  `NotImplementedError` is a **`ScriptError`, not a `StandardError`**, so `rescue => e` and
  ActiveJob's `retry_on` silently do **not** catch it — a rescue-based gate fails to exactly the
  500 it was meant to prevent. A 501 from `ChunkRemote#write` would also be *factually wrong* (the
  caller used the wrong door), and a controller rescue would launder an s3 **misconfiguration**
  into a routine response. Keep `NotImplementedError` un-rescued and loud.
  **`test/architecture_invariants_test.rb` enforces this.**
- **`devices` is ungated on purpose:** a device token is the only credential the v1 API accepts,
  so gating it makes a share deployment's whole v1 API unauthenticatable — and a test that mints
  the token in Ruby instead of calling the endpoint stays green over that. `begin_upload`/
  `finalize_upload` gate on `syncable`, not `!port_writable?`.
- **`S3` is the one backend where `presignable` is TRUE and `versioned` is FALSE** — that
  combination is its point. §15 (bytes out of Rails) **survives** there (a bucket has a URL
  signer); §5 (keep versions) does **not**. The other two agree (chunk_remote true/true, share
  false/false), so S3 is the counterexample that forbids collapsing one into the other.
- **Two deliberate invariant departures, scoped to storage we don't own — do NOT "fix"
  these back.** §5 can't hold on a plain share (the user's overwrite in Finder destroys the
  old bytes) → share/s3 are **current-state only**, restore stays chunk_remote-only. §15 can't hold
  for a mounted directory, which has nothing to presign → share streams via **`send_file`**.
- **`send_file` + `x_sendfile_header` is the whole X-Accel story — there is no nginx here.**
  Deployment is kamal-proxy (Go) and `x_sendfile_header` is **nil**, so `Rack::Sendfile`
  no-ops and `Rack::Files` is the only branch that runs. The knob stays **commented** in
  `production.rb`: enabling it would **silently serve empty bodies** for every share download.
- **`Delivery`'s three variants are three MECHANISMS** — `Redirect` (s3), `SendFile` (share),
  `Stream` (chunk_remote) — consumed only in **`FileDelivery#deliver_file`**, never a built path.
  `disposition:` is **required**: nil reads as **inline**, silently, on S3 only, signed into the URL.
- **`stat_all(user, node_ids:) -> Hash keyed by node_id` is a port verb**, and **a missing
  node is an ABSENT KEY, not a raise** — `stat` is asked about one node so `NotFound` is its
  whole answer, but a bulk caller holds a **list**, and a row tombstoned mid-page must not
  404 the page. The shared contract pins three things, and **only the third fails for a
  loop** (`node_ids.map { stat }` is behaviorally identical): the query count must be
  **constant in N**, asserted as constant rather than a literal (chunk_remote needs 2, share/s3 1).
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
- **An unmounted share must never read as "your file is permanently gone":** `undelete` and
  `read` raise **`FetchError`** (retryable → 503), not `NotFound` (terminal → 404).
  `FetchError` → 503 and `UnsupportedOperation` → 422 are mapped once, in `FileLayerRescues`.
- **A clobber is `UnsupportedOperation` on all three verbs.** "The destination is taken" is ONE
  condition that `write`/`move`/`undelete` all meet, so it has one answer: not `NotFound` (a
  duplicate-name upload then says "File not found." about a file in the list behind the alert), and
  not `FetchError` (the *retryable* answer; a clobber never succeeds on retry). If a caller must
  branch, the answer is a **subclass**. A controller that rescues `NotFound` but not
  `UnsupportedOperation` turns a clobber into an uncaught 500, which no adapter suite can see.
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

### 14b. The library scan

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

### 14c. Addons and GPL sidecars → **`docs/invariants/addons.md`**

**Read that file before touching** `app/models/addons/`, `app/controllers/tools/`,
`sidecar/`, the addon SDK, or the save door. It holds the GPL-sidecars-over-HTTP rules and the three
shipped bugs behind them, the one output path (`Addons::LibraryOutput`), the manifest/registry
refusals, the ctx + capability contract and `Host::LEVEL`, the save door's two wire shapes and its
collision rules, the service proxy's content-type allowlist, and the SDK's reject-never-normalize
rules. This anchor stays because code cites `§14c`.

### 14d. The maker web layer

- **Server-rendered Hotwire on the app's models, session-authed — NEVER the device-token v1
  API.** `/v1/*` is Bearer-token; the web app is cookies. Consequence: web controllers are not
  limited to what the JSON API exposes.
- **Controllers expose only the seven REST actions** (`index show new create edit update
  destroy`); **a new verb is a new resource controller**, never an eighth action on an existing
  one. Guard: `test/rest_actions_test.rb`, which also refuses a route naming any other action.
- **`Public::` STANDS ON `ActionController::Base` AND NEVER READS THE SESSION** (guard:
  `architecture_invariants_test.rb`): a private project 404s even to its signed-in owner, unlisted
  needs its token, and `Project::Publication#permits?` is the ONE answer to "is this file public".
- **The `port_writable?` two-door branch is written out ONCE** (`Addons::LibraryOutput`).
  `Library::Folder`, `FilesController#destroy`, `Trash::RestoresController#create` and `Node::Move`
  do not branch, because the port answers on every backend. **`LibraryOutput` keeps its branch
  because the two-phase presigned upload genuinely IS a different flow from POSTing bytes**, not
  the same verb behind two doors; a NEW copy needs that same argument. (Excluded on purpose:
  `require_capability!` gates and views that pick an upload FORM — those select a UI, which is
  `port_writable`'s stated job.) **This count is not §14c's chunk-internals-reference count**
  (which is zero) — two counts agreeing is coincidence, not identity, the same warning this file
  gives about `scannable`/`port_writable`.
- **A verb more than one caller performs lives in `app/models`, never re-inlined per action — and
  outside `app/models`, code calls it as a method on the record** (`node.move_to`, `project.attach`),
  **never on the nested object that implements it** (`Node::Move.new(node).to`); guard:
  `test/model_methods_test.rb`, which lists each object's entry points. **A nested object is built
  from its record and reads the user from it. `user` is named only as a receiver, as what a
  library-wide object is built from, or first in a function handed bare ids (the port); an
  operation handed two records refuses when their owners differ** (`Project::Attacher#same_owner!`).
- **NOTHING HERE REACHES `Sync::` AT ALL — the seam guard asserts ZERO, WITH NO ALLOWLIST, and must
  stay that way.** `test/architecture_invariants_test.rb` is Ripper-token-checked rather than a
  `/Sync::/` regex, because a regex false-positives on `app/jobs/library/trash_purge_job.rb`'s own
  operator-facing error string, which names "Sync::Gc" in prose with zero real references. **If a
  maker-layer change needs to touch sync, the changelog, conflicts, locks, or the mounts, the
  boundary is wrong — stop** (§14j). A violation fails `bin/ci`.
- **CODEMIRROR IS ONE VENDORED BUNDLE AND EXACTLY ONE IMPORTMAP PIN. Never
  `bin/importmap pin @codemirror/*`.** Two copies of `@codemirror/state` make facets and
  `StateField`s fail to match by object identity, and CM6 responds by **silently ignoring the
  extension** — no error, no console warning, the editor just renders without the feature.
  `test/ci_hygiene_test.rb` fails the build if a per-package pin appears, and asserts it parsed the
  importmap first so it cannot go vacuous. The artifact is built by `bin/build-codemirror` from
  `vendor/javascript/codemirror-entry.js` with **every resolved package pinned** — pinning only
  the direct ones leaves `@codemirror/state` itself floating, and a build-twice digest check passes
  over that happily, because the registry does not move in two minutes.

- **The file-type vocabulary and the preview surfaces → `docs/invariants/files-preview.md`.**
  Read it before touching `FileAttachment`'s tables, `app/models/previews/`, `app/models/library/listing*`,
  `FilesController#preview_kind`/`#index`, `Files::{Thumbnails,Embeds}Controller`, `app/views/files/`, `thumbs_controller.js`,
  `modelviewer_controller.js`, `bin/build-o3dv`, `Node`'s display scopes or `SandboxController`/`HtmlSandbox`.
  **Add an extension in `ROLE_BY_EXT` only.** It holds `EXT_RE`, the `role` column, extensionless text, the poll,
  dot-files, the 3D engine (LGPL wasm §9, no CDN, the named route, `three`, the up-axis), the sandbox (no `allow-same-origin`).
- **A `form_with` that is missing `scope:` emits param names the controller's `require`
  rejects — and a nested-hash test cannot see it.** `form_with model:` on a **namespaced** model
  scopes to the namespaced param key, not the one the controller requires; and `form_with url:`
  with **no `model:`/`scope:`** has a blank `object_name`, so `fields_for :task` emits
  `name="[task][title]"`, which Rack parses to the **literal key `"[task]"`** → `ParameterMissing`
  → **a hard 400**. `button_to ... params:` builds hidden inputs *without* the builder, so sibling
  buttons keep working and it reads as a feature quirk. Plain `f.text_field` on a blank
  `object_name` is safe (flat `name="title"`); **`fields_for` is what interpolates brackets**. A
  test that POSTs `params: { x: {...} }` as a Ruby hash bypasses the form entirely. **Assert the
  rendered field name.**
- **AN ERB COMMENT ENDS AT ITS FIRST `%>`, SO ONE THAT QUOTES A SNIPPET CONTAINING ONE PRINTS ITS
  OWN PROSE INTO THE PAGE** — and **no `assert_select` in this suite can see it**, because the
  defect produces a TEXT NODE and every assertion here asks about ELEMENTS. Never write `<%= … %>`
  or a bare `%>` inside a `<%# … %>`; describe the wrong spelling in words. Guarded on the RENDERED
  OUTPUT by `test/integration/web/template_hygiene_test.rb` (a static template scan is weaker — it
  has to guess whether the text after a terminator was meant to be markup or prose).
- **A `data-controller` NAME THAT RESOLVES TO NOTHING IS A SILENT NO-OP, SO DELETING A STIMULUS FILE
  CAN DELETE A FEATURE WITH NOTHING ANYWHERE GOING RED.** Stimulus neither throws nor warns on an
  identifier it cannot resolve, and a request test proves the endpoint works, not that the only
  thing that CALLS it is still alive. Guarded by **`test/stimulus_hygiene_test.rb`**, which DERIVES
  every registered identifier from the filenames by replicating stimulus-loading's own rule rather
  than listing them (a new controller needs no test edit), and sweeps **both** spellings —
  `data-controller="a b"` (several names per attribute) and the Rails `data: { controller: "a" }`
  hash, which a literal-attribute grep misses. The reverse direction — a controller file no view
  names — is deliberately NOT an error. `data-controller` is the COMPLETE set: Stimulus resolves
  `data-action` and `data-*-target` only for a controller attached through it.
- **`back_target_path` COMPARES THE REFERER'S ORIGIN AND THEN DISCARDS IT** — only a root-relative
  path ever reaches an `href`, so a cross-origin referer is DROPPED, never sanitised and re-emitted.
  Do not "improve" it into accepting a URL param: a file page has seven entry points, and a param
  would be seven call sites that must agree plus an eighth that silently reverts to `files_path`.
  A referer equal to the current page must keep falling back — notes and move conflicts both
  redirect to the page they came from.
- **A DELETED FILE IS HIDDEN FROM A PROJECT IMMEDIATELY AND ITS ROW DESTROYED ONLY AFTER THE GRACE
  WINDOW, AND THE ASYMMETRY IS THE POINT.** `Library::Reconciler` tombstones rather than destroys, so
  a tombstone is one undo away from returning with the **same `node_id`** — which is what every
  attachment, BOM link and tag is keyed on. Hiding is reversible, so `ProjectsController#show` does it
  at once; destroying is not, so `FileAttachment::Reaper` waits. Collapsing the two — destroying on
  sight — turns "restore from Trash" into "restore, then re-file it into every project by hand".
  `Node::Dead` owns the one definition of `reapable?`, shared with the preview reaper; its index
  reads `user.nodes`, **NOT `.present`**, because a tombstone is exactly what tells "revivable" from
  "gone for good" and filtering it out reaps every tombstone with no grace at all.
- **A `*_belongs_to_user` VALIDATION GUARDED ON `if: <fk>.present?` MAKES A DANGLING ID LOCK THE
  WHOLE ROW, SO EVERY REFERENCED MODEL NEEDS A `dependent:` — AND `:nullify` IS THE WRONG ONE FOR
  `BomLine#inventory_item_id`.** A dangling id *is* present, so the check runs on every save
  and refuses edits to unrelated fields; `Supplier`→items/bom_lines and `Location`→items therefore
  nullify. A BOM line cannot: `exactly_one_target` then sees no target and refuses the row anyway —
  the identical permanent lock with a different message — so `InventoryItem#release_bom_lines`
  copies the item's name into `part_name` (and its supplier, where the line names none and that
  supplier still resolves — copying a *dangling* one recreates this very lock on the row just
  rescued) and only then drops the pointer. Never "tidy" that callback into a `dependent:` on the
  association; the statements must run in that order, and the name is unrecoverable one moment
  later. **The targetless filter tests `[nil, ""]` and BOTH ARMS ARE REACHABLE** — the API accepts a
  create carrying a blank `part_name`/`node_id` beside an inventory item, because
  `exactly_one_target` counts with `present?` — so narrowing it to `nil` converts that line to
  nothing and locks it. The whole method is user-scoped, unlike the *association-level* nullifies on
  Supplier/Location, because it writes this user's data into a row: clearing a pointer can only
  repair an illegal cross-tenant reference, whereas writing a name into someone else's row would
  disclose one.
- **`Current.library_unreachable` IS SET ONLY WHERE A `FetchError` WAS RESCUED INTO DEGRADED OUTPUT** —
  the `Readme`/`MarkdownFile`/`RepoCard`/`GerberSets`/`GerberArchive`/`ThreeMfManifest` readers (`ThumbnailMap`'s setter cannot
  fire: `stat_all` is catalog-only on every adapter) — **AND THE BANNER NEVER PROBES THE PORT**: a page that did not touch the port says nothing (§2).
- **THE MCP DOOR IS TOKEN-AUTHED, STATELESS, AND ITS TOOLS CALL THE MODELS, NEVER v1 OVER HTTP**
  (`McpController`, `app/mcp/mcp_server/`). One JSON-RPC message per POST,
  no session, no SSE; a tool is scoped by the user in the server context and every finder starts
  from it (`isolation_test.rb`). The Settings door mints an assistant's device with **no sync
  grant** and shows the token **once, rendered, never through the flash**.
- **Inside `app/mcp/`, write a top-level `Library`, `Bom` or `Projects` constant with a leading
  `::`** (`::Library::Tree`, `::Bom.transaction`). `McpServer::Tools` defines modules of those
  names, so the bare spelling resolves to the tool module and raises `NameError` or `NoMethodError` at call time —
  and no boot or eager-load check sees it, because a method body is not evaluated until it runs.

### 14e. Architecture and process

- **A remote-mounted filesystem does NOT work over the WAN.** rclone/JuiceFS mount =
  synchronous metadata round-trips → ~1 s/file. Every production system uses **local metadata +
  async sync + on-demand hydration**. That is the whole reason this architecture exists, and why
  `chunk_remote` mirrors rather than asks (§2). Do not go back to a remote mount.
  (`docs/reference/roads-not-taken.md`; JuiceFS itself was abandoned for chatty WAN metadata, no
  internal ACL, and FUSE-driver licensing.)
- **Edge-SQLite (Cloudflare D1, Turso) can't back a mount** — no driver + chatty-metadata
  latency. They *would* fit the coarse-manifest model, but we use Rails + Postgres/SQLite to
  stay self-hostable (D1/DO are Cloudflare-locked → break self-host).
- **The sync model makes multi-tenancy SIMPLE** (coarse API + `user_id` scoping) — the
  opposite of the mount model's credential gymnastics. Tenant = user for v1.
- **Permissive licensing is a hard constraint** (§9).
- **DB: Postgres managed, SQLite self-host, one adapter-agnostic codebase.** No PG-only SQL in
  the hot path.
  **`User#next_seq!` HAS NO CALLER IN THIS APP AND IS NOT DEAD CODE TO SWEEP.** `users.head_seq`
  is still served to a joining device by `V1::Devices::LoginsController` as its starting changelog
  cursor. The method's lock-ordering rule — take `FOR UPDATE` on the user row FIRST, before any FK
  insert takes `FOR KEY SHARE`, or two concurrent commits deadlock on the upgrade — governs the sync
  server's commit path and lives in **that repo's** CLAUDE.md. Do not reintroduce a pooler boot
  guard for it here. The two places this process locks the user row (`Provisioning`,
  `ChangelogSync`) take the lock FIRST, as it asks. **A statement-mode pooler still breaks the sync
  server** — that constraint relocated, it did not disappear.
- **`config.active_storage.variant_processor = :disabled`, and it must stay that way.**
  `load_defaults 8.1` sets it to `:vips`, which loads `ImageProcessing::Vips` → `ruby-vips` at
  boot. This app deliberately ships **no `ruby-vips`**: every thumbnail shells out to the
  `vipsthumbnail` BINARY, so there is no in-process libvips thread pool to deadlock the fork-based
  parallel test runner. Since activestorage **8.1.3.1** an eager `require "image_processing/vips"`
  runs under `:vips`, and its LoadError ("ImageProcessing::Vips requires the ruby-vips gem") matches
  **neither** arm of the engine's own `rescue` (`/libvips/`, `/image_processing/` — note the
  underscore), so it **takes the whole boot down**. `:disabled` is the engine's supported answer and
  removes that code path STRUCTURALLY. **Do not "fix" this by adding `ruby-vips`** — that
  reintroduces the deadlock the subprocess design exists to avoid.
- **Server presigning is local** (HMAC) — you can verify chunk URLs without the storage being
  reachable.
- **`database.yml`'s `timeout:` IS A PRODUCTION SETTING AND A CONCURRENCY CEILING, NOT A TEST KNOB.**
  It sits in the `default: &default` anchor, so **self-host SQLite inherits it**, and it is how long
  a writer waits for SQLite's single write lock. **15000** covers a stalled **fsync** (§12.7), where
  the waiter raises while nothing is actually wrong. **Do not raise it further as a reflex** —
  production runs `RAILS_MAX_THREADS: 16` on one Puma worker, so 16 requests can each sit here for
  the full wait and occupy every thread, the same head-of-line argument §14c makes for
  `ADDON_SERVICE_MAX_TIMEOUT`; if writes still time out the answer is fewer concurrent writers or a
  faster disk. **`PRAGMA busy_timeout` reads 0 and that is EXPECTED** — Rails applies it through
  the gem's `busy_handler_timeout`, which has NO READER, so only behaviour proves the setting took
  effect: `test/sqlite_concurrency_test.rb` times a blocked writer, and pins WAL + IMMEDIATE too.
- **A FAKE THAT SHARES THE CODE'S MISUNDERSTANDING CONFIRMS IT.** `FakeS3` once decoded
  `copy_source` with `CGI.unescape` while the adapter encoded with `CGI.escape` — exact inverses,
  so the suite was green over **silent permanent data loss on any filename with a space** (real S3
  reads `+` as a literal plus). The adapter uses per-segment `ERB::Util.url_encode`. **Assert the
  WIRE format, not the round-trip**, and mutation-check a guard by reverting the code it guards.
  Watch for this shape wherever a fake and the code under test share an assumption.
- **Checking beats reasoning** — probe, don't argue. Corollary: **a stale open-list is worse than
  none**: it spends the next reader's attention on finished work, **and hides unfinished work
  behind a row that says done** (§15).
- **A REFERENCE COUNT IS NOT A COUPLING COUNT.** Many grep hits are prose, and the real coupling
  can sit in a few wiring sites and one test file. Grep, then read what you counted.
- **The suite being green is not evidence a guard works** if the guard's precondition is
  never established in test (see the `STORAGE_BACKEND` 500 in §14a, and the form `scope:` bug
  in §14d). Drive the real request.
- **A SECURITY GATE REPORTS ON THE CODE, NEVER ON HOW CURRENT THE SCANNER ITSELF IS.** The Rails
  scaffold's `bin/brakeman` unshifts `--ensure-latest`, which turns `bin/ci scan` red with zero
  warnings and no code change the day brakeman cuts a release — and §15 makes a red `bin/ci` block
  every PR. Offline it does not even fail cleanly (`Gem.latest_spec_for` returns nil and
  ensure_latest raises `NoMethodError`). Gem freshness belongs to **Dependabot**, off the critical
  path. A binstub that injects flags is also a **second, invisible definition of a gate** that
  `config/ci.rb` claims to define alone. `rails app:update` will offer the line back;
  `test/ci_hygiene_test.rb` refuses it, and refuses any other injected argument.
- **A SOLID STORE IS NOT WIRED UNTIL `config.<x>_store` SAYS SO.** The gem, `config/cache.yml`, a
  `cache` role in `database.yml`, `db/cache_schema.rb` and a persistent volume are not enough:
  with `config.cache_store` left at the scaffold comment, production resolves to a `FileStore` in
  the container's `tmp/`, wiped every deploy. **Resolve it by running
  `Rails.application.config.cache_store`, not by reading the file.**
- **THIS APP IS NOT A BROADCASTER** — no channel, no subscriber. Deleting the `mount` from
  `config/routes.rb` does **not** remove `/cable`: ActionCable's engine re-prepends it from
  `mount_path` in an `after_initialize`. A device's nudge is `tinkerex-sync`'s. `test/cable_absent_test.rb`.
- **RATE LIMITING COUNTS IN A CACHE, AND `NullStore#increment` RETURNS NIL.**
  `ActionController`'s `rate_limiting` is `count = store.increment(...)` then
  `if count && count > to`, so a throttle backed by the test env's default store fires **never**
  — a rate-limit test then fails for the wrong reason, and a "normal requests still work" test
  passes whether or not the throttle exists. `config.action_controller.cache_store` is the knob
  (real store for limits, caching still off). **Counters key on `request.remote_ip`, which is
  127.0.0.1 for every integration test**, so `test_helper.rb` clears them per test — without
  that, one worker's budget is spent across its whole suite and unrelated tests fail as
  `302 → /users/sign_in`.
- **A CSP HEADER THAT PARSES IS NOT A CSP THAT WORKS — only a browser knows** (the system tests'
  SEVERE-console check). An empty `'nonce-'` (`session.id` is nil before a session exists) makes
  Chrome **discard the whole `script-src` directive** on anonymous pages, and `frame-ancestors
  'none'` contradicts the app's own same-origin PDF iframes. Ship a policy **report-only** first,
  and keep `frame-ancestors` consistent with `X-Frame-Options` (`SAMEORIGIN` → `'self'`).
  **Importmap too:** `pin_all_from` stores a DIRECTORY, expanded only at render, so
  `importmap.packages` lists **0** `controllers/*` pins while the page renders all of them
  (importmap-rails 2.2.3): assert on the render.
- **`assert_select`'S ARGUMENTS AFTER THE SELECTOR ARE NOT WHAT THEY LOOK LIKE** (rails-dom-testing
  2.3.0). **A Regexp in `[attr=?]` never regex-matches** (`matcher_for` quotes it as a literal;
  `text: /…/` does match), **and from nokogiri 1.19.5 neither does one with a BACKSLASH in it through
  `:match('attr', ?)`:** the CSS parser decodes string escapes per spec, so `\A` arrives as a newline
  and `\(` as `(`. Read the attribute off `css_select` instead, or hand `[attr=?]` a String. **A trailing
  String is the TEXT comparator, not a message:** one value goes to each `?` and the NEXT is the equality
  test, so `"a[href=?]", path, "links the file"` fails on correct markup; put `nil` or a hash before it.
- **Query cost is a property nothing asserts unless you assert it.** An eager load not extended
  for a new association (rich text on build-log entries) adds a query per row, invisible to a
  green suite. Guards live in `test/integration/web/page_query_budget_test.rb` and assert
  **constancy in N**, never a literal: the counts differ per `LIBRARY_BACKEND`, so a literal pins
  one leg and fails the other two.
- **AN APP MUST NOT POINT A SYNCHRONOUS HTTP CLIENT AT ITSELF.** Serving addon bundles from this
  app's own `public/` over `ADDON_SOURCE_URL` makes every asset fetch a **nested** request into the
  same Puma pool already servicing the outer one — reentrancy that stalls requests for seconds and
  404s some when `Net::HTTP`'s read timeout fires before a thread frees up. Dev/test use
  `ADDON_SOURCE_PATH` (`Addons::Source::Local`), reading `public/addons` off disk;
  `ADDON_SOURCE_URL` stays for the genuinely separate static container, which has its own pool.
  Even `Source::Local` needs more than Puma's stock `threads 3, 3` in a real `bin/rails server`,
  because `config.enable_reloading = true`'s per-request interlock adds overhead that several
  near-simultaneous asset requests expose — `RAILS_MAX_THREADS=16` fixes it; production and the
  test env don't carry it.
- **A GUARD THAT SKIPS ON THE THING IT ASSERTS IS VACUOUS.** A boot test that skips when
  `defined?(Sync)` skips every test under the mutation that loads the engine, and reports
  **success**. Skip on whether the leg was **invoked**, so absence is the claim rather than the
  precondition.
- **A GUARD THAT SCANS A DIRECTORY DIES SILENTLY WHEN THE DIRECTORY LEAVES.** `assert_empty
  offenders` over a glob that has become `[]` passes perfectly over nothing. **Assert the scanned
  set is NON-EMPTY before trusting what it reports.** Any guard whose subject is a path can be
  silently retired by a move.

### 14f. Project-folder intake → **`docs/invariants/project-intake.md`**

**Read that file before touching** `app/models/project/intake{.rb,/}`, `app/models/project/filing.rb`,
`app/models/project/discovery.rb`, `app/models/project/attacher.rb`,
`app/models/project/folders.rb`, `app/jobs/project_intake_job.rb`,
`app/jobs/project_discovery_job.rb`, or `Library::ScanJob`'s post-reconcile sequence. It
holds both halves of the feature: **Discovery** — a folder dropped directly under `Projects/` with
no claimant becomes its own project, the statelessness and dismissal rules, the two caps, the
can't-fail slug, and why `#place` resolves under the folder's own node rather than a path rebuilt
from the slug — and **Filing** — the sweep that attaches and files what is loose at a project
folder's root: the seven doors it must cover with one reader instead of a hook per door, the two
collision checks (409 vs 422), the eager-nudge and changelog-pull triggers, and the ScanJob
ordering that makes a race a correctness bug rather than a timing quirk. This anchor stays because
code cites `§14f` (`grep -rl '§14f' app/ lib/ test/`).

### 14g. Deploy secrets → **`docs/invariants/deploy-secrets.md`**

**Read that file before touching** `.kamal/secrets*`, `bin/secret`, `bin/secrets-preflight`,
`config/deploy*.yml`, or an accessory's env. It holds why the preflight is not optional (kamal
cannot notice an unreadable secret), the per-destination rule, what may live in `secrets-common`,
the redirection-order leak, and the accessory-secrets rule. `docs/guides/DEPLOY.md` is the operator
companion. This anchor stays.

### 14h. Shape measurement, the Measure view → **`docs/invariants/measure-view.md`**

**Read that file before touching** `app/models/previews/`, `Previews::Geometry` and
the four formats that feed it, `measure_controller.js`, `lib/print_sheet.js`, `lib/shape_svg.js`,
`lib/export_svg.js`, or anything that reads a `previews` row. It holds the per-format
`PAYLOAD_REVISION` arithmetic, the `available?`/`available_for?` split, the flatten/thin rules
(measure before thinning), the circularity floor, the staleness axes, Z-up, the print sheet's
mm-scale mechanism, and the `g` curve descriptor + SVG export. This anchor stays: code cites `§14h`.

### 14i. Backup and restore → **`docs/invariants/backup-restore.md`**

**Read that file before touching** `ops/backup-db.sh`, `bin/backup-db`, `bin/restore-db`,
`bin/backup-status`, or `bin/backup-cron-install`. **`bin/ci` gates only their destination table** —
the rest is shell, cron and docs, and the shared failure mode is *you find out when you need a restore*.
The single-site rules live inside `ops/backup-db.sh` itself; that file carries the cross-file ones,
including the unencrypted-archives decision. This anchor stays.

---

### 14j. The maker/sync boundary

> **THE BOUNDARY IS A NETWORK, NOT A NAMESPACE (§12.12).** The sync engine is not a dependency and
> `Sync::` is undefined in this process; `bin/ci`'s seam guard asserts ZERO references with **no
> allowlist**. **The engine-side rules** (refcount GC, `next_seq` ordering) **live in
> `chaim354/tinkerex-sync`'s own CLAUDE.md** — do not re-derive them here; if you need one, you are
> working in the wrong repo. **What couples the two repos is the WIRE**, checked by
> `bin/ci test-chunk-remote` here (the full suite against the booted sync-server binary) plus the
> conformance corpus there.

Four rules survive on **this** side of the boundary:

- **A BUNDLED RUBY PROCESS THAT SPAWNS A SECOND RAILS APP MUST STRIP `BUNDLE_GEMFILE`/`RUBYOPT`
  FIRST, OR THE CHILD SILENTLY BOOTS AGAINST THE WRONG GEMFILE.** `bin/ci` (via `config/boot.rb`'s
  `require "bundler/setup"`) sets `BUNDLE_GEMFILE` to THIS repo's Gemfile and a `RUBYOPT` that
  force-requires `bundler/setup`, **process-wide**, and a second app's own `config/boot.rb` does
  `ENV["BUNDLE_GEMFILE"] ||= …`, so the INHERITED value wins — and the child fails only where the
  two lockfiles diverge (a route that 404s while `/up` answers). Clear
  `BUNDLE_GEMFILE`/`BUNDLE_BIN_PATH`/`BUNDLE_LOCKFILE`/`BUNDLER_VERSION`/`BUNDLER_SETUP`/`RUBYOPT`/
  `RUBYLIB`, never `PATH`/`GEM_HOME`/`GEM_PATH` (how the shell finds `ruby`). **Nothing here spawns
  a second Rails app today** (`test/log_cli_test.rb` clears the seven for `bin/log`), so the next
  script that does must clear them itself — or fail silently and plausibly.
- **`V1::BaseController` STANDS ON `ActionController::API`**, never on a base class from the
  engine: a superclass resolves when the class body loads, so without it this app's own API cannot
  eager-load. It deliberately does **not** include a capability gate — no controller under
  `app/controllers/v1/` calls `require_capability!`.
- **`Device` IS HOST-OWNED AND STAYS HERE.** Its token is the ONLY credential the whole v1 API
  accepts, so an app that did not own it could not authenticate its own API without the sync server
  reachable. The sync server carries its own `devices` table; the two are separate populations
  joined only by the per-user `users.sync_device_token` (§8).
- **DEVICE AUTH IS DUPLICATED ACROSS THE TWO REPOS BY STRUCTURAL NECESSITY.** Neither side can
  require the other, and **nothing checks that they agree**. Change device-token verification here
  and change `crates/tinkerex-sync/src/auth.rs`'s `authenticate` in the same breath — EXCEPT the one
  deliberate split: only this side idle-expires and revokes a token. The sync side has neither yet,
  so a device's SYNC token outlives its maker token until that repo's follow-up lands
  (`Device#sync_device_id` waits).

### 14k. The model catalog and shelves → **`docs/invariants/model-intake.md`**

**Read that file before touching** `app/models/{model/intake*,library/tree.rb,model/folder.rb}`,
`app/models/{model,item}.rb`, `app/views/files/_model_strip.html.erb`, `app/jobs/model_intake_job.rb`, or `models`'
`origin`, `auto_node_id`, `folder_node_id`, `dismissed_at`. Nearest-shelf; a shelf is a PATH and a model
a NODE ID; dismissing is not deleting; ScanJob ordering; `path_for`'s cycle guard and memo; Model and
Item are TWO catalogs; which files a model claims and which model a folder shows; `rake models:prune`.

### 14l. Editing, committing and history in a repository → **`docs/invariants/git-editing.md`**

**Read that file before touching** `app/models/git/`, `app/models/library/working_tree.rb`,
`app/controllers/repo_{commits,histories}_controller.rb`, `FilesController#update`, `Files::{Histories,Revisions,`
`Restores}Controller`, the `editor`/`diffview`/`history` Stimulus controllers, or `test/support/git_repo_fixture.rb`.
The rules most often undone: bytes the catalog tracks go through the port and
bytes git owns never do; ask `local_worktree?`, never an adapter class; `index.clear` is never
written; content against HEAD's blob, never a stat; a `.lock` is refused, never deleted; the history
walk is ALWAYS capped and `stopped` reaches the view; restore writes a pending edit, never a commit.

### 14m. The web shell and design system → **`docs/invariants/design-system.md`**

**Read that file before touching** `app/assets/stylesheets/`, `app/views/layouts/`,
`app/helpers/shell_helper.rb`, the `theme`/`rail`/`toast` Stimulus controllers, or any template's
class names. The rules most often undone: the `@layer` order opens
`application.css` and every rule of ours is layered, `vendor-overrides.css` alone is not; a
component selector is defined in `components.css` and nowhere else; theme and rail state are
cookies the layout renders, never an inline script; the classes the tests pin and the ones the addon
bundles build markup with keep their names through any restyle. Guard: `test/css_hygiene_test.rb`.

## 15. Working agreements for the coding agent

- Permissive licenses only (§9); check new deps.
- **Keep bytes out of Rails** — presigned URLs, control plane only.
  **Active Storage's `direct_uploads` route is REMOVED**: `ActiveStorage::DirectUploadsController`
  descends from `ActiveStorage::BaseController`, **not** `ApplicationController`, so it is live and
  **unauthenticated** — an anonymous POST mints a real `Blob` and gets a signed upload URL.
  `config/routes.rb` shadows it with a 404. **The shadow path derives from
  `ActiveStorage.routes_prefix` and must never be hard-coded** (the engine scopes its own
  routes to that prefix, so a literal silently stops shadowing if it is ever configured), and
  `draw_routes = false` is NOT the fix — `Preview` uses `has_one_attached :asset`
  served via `url_for`, so the blob routes are load-bearing. Verify by driving a real request:
  `recognize_path` reports the engine's route for a proc endpoint and is the wrong instrument.
  Rich text is text-only on the server too (`TextOnlyRichText`), not just in the editor.
- **Local-first**: metadata reads hit local tables, never the WAN (§2, §14a).
- Adapter-agnostic server code (SQLite + Postgres) without perf compromise.
- **Versioning and restore are the sync server's** on `chunk_remote`; share and s3 are
  current-state only, deliberately (§14a). Do not add a version table here.
- **MUTATION-CHECK EVERY GUARD YOU WRITE.** After a test that exists to *forbid* something goes
  green, break the thing it guards and confirm it goes **RED** — then restore. A guard that has
  never failed has not been shown to work. This is the cheapest defence against this repo's
  dominant failure mode, **a green suite over something that never worked** (the `scope:` form bug,
  `FakeS3`'s inverse encoding). There is no budget argument against it.
  **Assert the narrowest true thing, then mutate to prove each assertion carries weight** — in
  `ArchitectureInvariantsTest`, a mutation that keeps the count at 1 while *moving* the reference
  is caught only by the second assertion; count alone would have passed.
  **A TIMESTAMP COMPARED AT `.to_i` IS A GUARD THAT USUALLY CANNOT FAIL** — `.to_i` is whole
  **seconds**, and the row you are asserting about was written in the same second as the thing you
  fear overwrote it, so the mutation stays green. Two fixes, both cheap: separate the two events in
  time (`travel_to(3.days.ago)` around the setup, so a `now()`-style regression fails by three
  orders of magnitude instead of by nothing), or assert a **content** column that is nil until
  something writes it rather than a timestamp at all.
- Write tests; prefer a **probe over an argument** — §14e.
- **Do not add sync-engine or desktop-client knowledge to this file.** If a change here needs to
  reason about how the changelog is built, how commits are sequenced, how chunks are refcounted, or
  how a mount adapter works, the boundary is wrong — stop, and check whether the work belongs in
  `tinkerex-sync` or `tinkerex-client` instead (§3, §14j).

- **EXECUTING A PLAN WITH SUBAGENTS: `.claude/commands/execute-plan.md` IS THE DEFAULT AND
  OVERRIDES ANY GENERIC SUBAGENT-DRIVEN LOOP A SKILL OFFERS.** Read it before dispatching; you do
  not need to be asked. Batch by FILE, run independent tasks in PARALLEL, no spec-compliance stage,
  and CAP each quality review to named claims — quality reviews themselves stay FULL-DEPTH. That
  file carries the measurements, and `/execute-plan` is the same content if you prefer to invoke it.

### Finishing work: commit, push, and open the PR without asking

On a **`claude/*` or other non-default branch**, when the work is complete and the gates are
green, **commit, push, and open a PR — do not stop to ask.** That is standing authorization;
treat it as the default close-out for a task, and use `/finish-branch` to run it.

- **Green means bare `bin/ci`** — every gate `bin/ci --list-ci` names, not a hand-copied list.
  Read the tool, not the prose.
- **The three backend legs are `test` (share), `test-s3` and `test-chunk-remote`, and all three
  must report identical RUN counts — `bin/ci` COMPARES them itself** (`Ci::LegRuns`, over the log
  each leg tees under `tmp/ci/`) and goes red when they differ or a leg wrote no summary.
  `test-chunk-remote` runs the full suite because there is no in-process chunk backend: if it ran
  less, **the primary deployment's backend would be the only one without full coverage** (it needs
  `../tinkerex-sync`, §13). Only RUNS are compared: assertions and skips differ between legs by
  structure, and assertion counts flap between runs of the *same* leg (`tinkerex#131`). A RUN
  difference means a test depends on the ambient `LIBRARY_BACKEND`.
- **Merging always needs an explicit go-ahead.** Never merge, never `--admin`-merge, never
  push to `main`.
- If the gates are red or the work is partial, **stop and report** — do not open a PR to
  "get it reviewed".
- State plainly in the PR what was verified and what was not.
- **THE ARC'S RECORD IS PART OF THE WORK, FILED AS THE PR OPENS — never a tidy-up afterwards.**
  `bin/log arc --from-pr <n>` after `gh pr create`, then **`bin/log close <n>` at merge — an arc
  NEVER closes itself**: the PRs are on GitHub, the record is a self-hosted Kaneo, and nothing
  bridges them. Deferred, it does not happen, and it is cheapest written while the numbers are in
  front of you. **The arc IS the PR body**, one command. One arc is one issue; a correction is `note`.
- **There is no sanctioned path that writes to `main` directly — deploy records included.**
  `bin/log deploy --image <sha>` files an issue instead: no file, nothing to commit, nothing to push.

### CI

- **CI runs on SELF-HOSTED runners only — never GitHub-hosted.** Every job uses
  `runs-on: [self-hosted, linux|macos|windows]`. GitHub bills *only* hosted runners
  (`ubuntu/macos/windows-latest`; macOS 10×, Windows 2×); self-hosted are **free**. So
  **never add `*-latest`** to a workflow.
- **RUNNERS ARE REGISTERED PER REPOSITORY. THIS REPO'S ARE THREE LINUX CONTAINERS ON THE UNRAID
  BOX** — `ci/runner/Dockerfile` + `ops/ci-runner-stack.yml`, on Docker host **192.168.1.146**
  (not .7 = NPM, not .95 = the Kamal VM). Measured 2026-10-22 via
  `gh api repos/:owner/:repo/actions/runners`: `tinkerex-unraid-1..3` online, labels
  `[self-hosted, Linux, X64, maker-unraid]`. **Their limits must SUM under the box**
  (`x-host-budget`; over-committed runners freeze it). **Re-measure rather than trusting this** —
  hence the date. Needs an **admin-scoped** token; `administration` is not grantable to a workflow
  `GITHUB_TOKEN`, so it **403s from inside Actions**.
- **`ci.yml`'s jobs target `linux`, and it is the ONLY workflow here.** `linux` is the family
  `preflight` itself runs on, so it is the circular case `test/ci_hygiene_test.rb` exempts —
  **keep the `CI_RUNNERS`/`ci/preflight.sh` mechanism anyway**: the failure it prevents is silent.
  A job matching no online runner does **not** fail — it queues 24 h at 0 elapsed, is
  auto-cancelled, and the PR sits UNSTABLE. Any future macos/windows job MUST be
  `needs: preflight` + `if:`-gated; the guard **derives** the exempt family from preflight's own
  `runs-on` rather than naming one. **Windows coverage is skipped, not passing.**
- **`ruby/setup-ruby` must NOT appear in a job that could be the Mac** — it assumes a hosted
  `/Users/runner` layout. The guard exempts a job whose labels prove otherwise, so a `linux` job may
  use it; none does, because the image bakes mise ruby 3.4.7 matching `.ruby-version`.
- Self-hosted machines are persistent: make dep-install steps idempotent (temp directories
  accumulate). On Unraid it binds on DISK too: `/var/lib/docker` is a **50 GB loop** whose
  exhaustion takes down every container on the box, so work dirs are bind-mounted to the array and
  an image rebuild must `docker builder prune -af`.

### Keeping the docs honest

- **THE RECORD (§11) is where an arc gets narrated. This file is not.** Add dates, branch
  names, suite counts and per-phase detail there.
- **What belongs HERE is an invariant** — something a future editor could undo by accident.
  Put it in §14, one line, with the consequence named. If it needs a paragraph of story to
  justify, the story goes in the record and the rule comes here. Write the rule; link the story.
- **AN INVARIANT THAT BINDS ONE AREA GOES IN `docs/invariants/<area>.md`, WITH A STUB UNDER ITS §14
  ANCHOR.** Not a demotion — a rule is loaded when it APPLIES instead of skimmed on every session
  that never touches it, and the stub names the paths that should send a reader there. **Keep the
  §14 anchor whatever you move**, because code cites sections by number and a citation resolving to
  nothing is worse than a long file. `test/docs_hygiene_test.rb` fails if a stub loses its file, a
  file loses its stub, or this file passes its line ceiling — and the ceiling is a **ratchet**:
  lower it as the file shrinks; argue in review before raising it.
- **AND IT MUST BE AN INVARIANT OF *THIS* REPO.** A rule about the sync engine or the desktop
  client goes in that repo's CLAUDE.md, however hard-won it was here. A rule nobody working in this
  repo can act on is pure tax. (Both sibling files carry an explicit "inherited, not audited"
  header — if you verify a section there, rewrite it and drop the warning for that section.)
- Update this file **and** file the arc when the architecture moves — **in the branch that
  moves it**, per the close-out rule in §15. A record written later is written from
  memory, and the measured numbers that make one worth reading are the first thing lost.
- **A DOC ROW THAT NAMES A COMMIT IS A CLAIM, AND NO GATE CAN CHECK IT — `bin/verify-fix-log`.**
  Nothing in `bin/ci` reads a ledger row, so a row is only as true as the moment someone wrote it:
  a row can name a SHA that belongs to a different fix, read NOT FIXED after the fix merged, or
  point at a pre-cherry-pick SHA that is not on `main`. **Run it while writing or amending a
  ledger** — that is when those errors are made. It is deliberately not a gate: it reads a dated
  snapshot of finished work, so gating it would check frozen history on every PR forever.
  **Verify a commit reference — or a count — the way you verify a guard, or it is decoration.**
