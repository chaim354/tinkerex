# Invariants — addons and GPL sidecars (CLAUDE.md §14c)

> This is CLAUDE.md's §14c. It binds when you are in
> `app/models/addons/`, `app/controllers/tools/`, `sidecar/`, or anything the addon SDK serves, and
> not otherwise. The `§14c` anchor still exists in CLAUDE.md, so every `§14c` citation in code
> resolves to the stub there, which points here.
>
> Read this file *before* editing an addon, a sidecar, the SDK, or the save door. The story behind
> any rule is in the record (CLAUDE.md §11). The public author-facing contract is
> `docs/addon-api-v1.md`.

- **Two sidecars exist, both GPL, invoked ONLY over HTTP and never linked** (§9): `sidecar/boxes`
  (GPL-3.0) and `sidecar/openscad` (GPL-2.0). Three shipping rules are guarded by
  `test/deploy_hygiene_test.rb`, because all three live in files the Rails process never loads:
  1. **`/sidecar/` is in `.dockerignore`.** The Rails `Dockerfile` does `COPY . .`, so without it
     the copyleft trees are baked into the permissive app image: never executed, but shipped, which
     is what §9 forbids.
  2. **Each sidecar's URL env var is explicitly blanked in `deploy.ovh.yml`.** The accessories run
     on the Unraid host and Kamal deep-merges `env.clear`, so otherwise the OVH overlay inherits an
     Unraid-only hostname, the addon reports itself available, and every call fails — worse than
     greying out.
  3. **Each GPL sidecar image carries its own licence text inside it.** We push these images to a
     registry, which is redistribution.
  The guard is directory-driven, so a new sidecar is covered the day it appears, and it asserts
  both that a sidecar has a `LICENSE` and that its Dockerfile COPYs it into the image — a discovery filter that only
  looks at sidecars with a `LICENSE` beside them skips the worse case, a sidecar with none.
- **`Tinkerex::Sidecars` (`lib/tinkerex/sidecars.rb`) is the one definition of a sidecar and its
  nine touchpoints, and the generator inserts its snippets — it has no template of its own.**
  `bin/rails generate sidecar`, `sidecars:check` (which `bin/publish-sidecar` runs first) and
  `test/sidecar_hygiene_test.rb` all ask it, so "complete" means one thing; the env name is
  `Services.env_key_for`'s, never a second spelling. Four things not to undo:
  1. **The six `# bin/rails generate sidecar inserts …` marker comments stay**, each exactly once, in
     `deploy.yml` (×2), `deploy.ovh.yml`, `docker-compose.yml` (×2) and `docker-compose.build.yml`.
     Without one the generator refuses before writing anything, and `bin/rails destroy` removes the
     EXACT text it inserted, so a hand-tidied insert is left behind.
  2. **A sidecar's URL stays explicit per deployment — no `http://tinkerex-<name>:8000` fallback when
     unset.** A convention would read every declared service as available before its accessory
     exists, and on OVH (no accessories) every call would fail instead of greying out. The cost: a
     new sidecar needs the three app legs redeployed, which `bin/publish-sidecar` prints on a first
     boot.
  3. **`Sidecars.valid_name?` asks Psych whether YAML keeps the name as itself.** Every snippet makes
     the name a bare key, and YAML 1.1 reads `no:`/`on:`/`null:` as `false:`/`true:`/`nil:`, so such
     a sidecar's touchpoints could never match; `[a-z][a-z0-9-]*` alone admits them.
  4. **`generators` stays in `config.autoload_lib`'s `ignore:`.** Production eager-loads `lib/`, and
     a generator is not server code (`Rails::Generators` is not loaded there, and the constant is not
     the one Zeitwerk expects at its path), so eager-loading it crashes the boot.
     `bin/rails zeitwerk:check` reports it.
- **A bundled third-party `.scad` must carry its own licence, and that is guarded in Ruby because
  `bin/ci` does not run pytest.** `sidecar/openscad/catalog/` redistributes other people's designs
  inside an image we push, so §9 binds per FILE: read the file's own header, not the repo's
  `LICENSE` — they can differ, and the file's can be more restrictive (the catalog's `NOTICE` records
  cases). `sidecar/openscad/tests/test_catalog.py` checks this but no `bin/ci` gate runs it. The
  guard that runs is in `test/deploy_hygiene_test.rb`, directory-driven over
  `sidecar/*/catalog/catalog.json`: every entry has a licence, an attribution and a pinned commit;
  no forbidden term (NC/SA/GPL, matched case-insensitively — `"-NC" in "cc-by-nc-sa-4.0"` is false);
  every `.scad` on disk is listed; every listed file and ref appears in `NOTICE`. It guards the DATA,
  upstream of every renderer.
  **Displaying the licence is the bundles repo's obligation** (`chaim354/tinkerex-addons`): the
  OpenSCAD UI is a bundle, `GET /generators` hands it `license`/`attribution`/`source_url` per entry,
  and nothing here can assert that a tile paints them. Do not "fix" that by asserting against the
  vendored bundle in `test/fixtures/addons/`: it has no sync guard, so a licence assertion against a
  stale snapshot would stay green while the live bundle dropped the line.
- **Addons are manifest-driven, not listed in this repo.** `Addons::Registry` builds `Addon`s from
  manifests fetched by `Addons::Source` and caches the index (`CACHE_KEY`, 5-minute `TTL`) only when
  `Source#cacheable?` says so — the source's own answer, not a class check, and the same question
  the two asset paths ask. Over HTTP it is true, so republishing a bundle IS the deploy and takes up
  to the TTL to be noticed; `Source::Local` (dev/test) answers false and is re-read every time.
  Caching assets and manifest differently serves fresh bundle bytes against a stale manifest.
  Three refusals:
  - A manifest missing a `REQUIRED` key, or declaring an `api_version` other than
    `Registry::API_VERSION`, is **skipped, not raised on** — one bad addon must never take `/tools`
    down.
  - A source outage returns `[]` for **that request only**, because the `rescue` sits **outside**
    `Rails.cache.fetch`; inside, a two-second blip greys every addon out for the whole TTL. A test
    of this needs a real `MemoryStore`: the suite's default `:null_store` cannot observe caching.
  **A skip is reported, never silent, and reporting changes nothing that is served.**
  `Registry.problem_with` is the one definition of why `build` refuses a manifest, and
  `Registry.problems` reports it, plus the two whole-index problems (an unreciprocated `states_key`;
  a duplicate key, reported but still served), in three places:
  - `bin/rails "addons:check[PATH]"` (`Addons::Check`, what tinkerex-addons' `bin/publish` runs),
    which exits 1 naming each problem and adds the on-disk checks: `key` is a single path segment,
    refused BEFORE any join and refused there rather than in Registry, which would change what
    production serves; `/tools/<key>` is asked of the ROUTER (`recognize_path`), never a
    reserved-name list, since `a.b` splits into a format and `new_menu` is shadowed; `<key>/`,
    `entry` and `pins` are present, NUL-free, and resolve INSIDE PATH by realpath on both sides,
    because the addons image copies a symlink as a symlink and one pointing outside dangles.
  - A notice on `/tools` in development and test only, never production, where the cards are read
    by the maker.
  - One `Rails.logger.warn` per problem per `Registry.all` call (per request), in every environment.
- **One generic surface serves every addon, with no exceptions** — `Tools::AddonsController` (page
  and save) and its per-resource doors (`Tools::AddonAssetsController`,
  `Tools::AddonServicesController`, `Tools::AddonStatesController`,
  `Tools::AddonStateRevisionsController`, `Tools::AddonFilesController`), which is why a new addon
  needs no Rails redeploy. There is no bespoke per-addon controller, view, route or gallery card, and
  none should be added back. The gallery is manifest-only, guarded by a CARD COUNT in
  `home_controller_test.rb` — the only assertion shape that sees a card the `@addons` loop did not
  produce.
  **Route order is load-bearing**: `tools/:key` matches any two-segment `/tools/*` path and shadows
  any such route declared after it, so every other two-segment `/tools/*` route goes above it
  (`config/routes.rb` says so). It does not collide with `tools/addon_states/:id/params` (four
  segments; Rails requires a segment-count match).
- **A built-in tool's key is reserved (`Registry::RESERVED_KEYS`).** `material` is routed above
  `tools/:key`, so an addon keyed it would be shadowed silently; `calculator` is the calculator's pin
  key. `problem_with` refuses both, so the skip is reported like any other problem.
- **An addon declaring a service this deployment has no URL for greys out, naming the service** (in
  the maker's words; the ENV VAR is named in Help's operator section and `docs/INSTALL.md`, not on
  the card). Without this, a deployment lacking the accessory shows an enabled tile whose bundle
  404s on its first `host.service.*` call. It is the second arm of `Addon#unavailable_reason`, after
  `min_host`; the host level wins when both are wrong, because on a host that cannot run the addon
  "set a sidecar URL" will not help. **`Addons::Services` owns the env-name derivation, once**,
  because `Tools::AddonServicesController#sidecar_url_for` needs the same answer and a second
  `"#{name.upcase}_SIDECAR_URL"` drifts silently — a wrong name returns nil, which reads as "not
  deployed". The manifest-vs-ENV split (spec §4.1) holds: the **declaration** check stays in the
  controller because it is the per-addon SSRF guard, and only the deployment-wide lookup is shared.
  A **blank** counts as unconfigured, because Kamal's `env.clear` blanks rather than removes (the OVH
  shape). This is cosmetic only: no addon door under `Tools::` gates on `available?`, so a greyed
  addon is reachable by URL, where its page shows the card's sentence in place of the bundle while
  every door behind it still answers. Do not read it as an access control.
- **Asset paths are REJECTED, never normalized** (§14a's `key_for` rule) — one guard,
  `Source.validate_asset_path!`, shared by the HTTP and `Source::Local` backends. A traversal test
  must plant a real file the traversal would reach, outside the source root, and prove it
  unreachable: asserting only a 404 proves nothing, since "refused" and "not found" both produce one.
- **`skip_forgery_protection only: :show` on `Tools::AddonAssetsController`** is needed because
  `verify_same_origin_request` (an `append_after_action`, not skipped by this) fires on any non-XHR
  JS response, which is what a `<script type="module" src>` load is; skipping the
  `verify_authenticity_token` before_action stops the request being marked for that check. On a
  GET-only action the CSRF-token check was already a no-op, so the skip's only effect is disabling
  the cross-origin-JS guard. Residual: the endpoint stays behind `authenticate_user!`, so a
  cross-origin `<script src>` remains a login-state / addon-inventory oracle (200 vs 404 via
  `onload`/`onerror`; no response bytes leak). Closing that is a product decision, not made here.
- **Each save writes ONE file — its output.** No `.params.json` is written beside it:
  `AddonState#data` records the params. They are served by `Tools::AddonParamsController` — one
  route for all addons, since `AddonState` is addon-agnostic — and the download serves the whole
  `data` hash, not `data["params"]`. `.params.json` files written before this are ordinary library
  files and must not be deleted by a migration.
- **`Addons::LibraryOutput` is the ONE output path**, backend-neutral on `port_writable?`. It reaches
  chunk-family storage only through port verbs (`begin_upload`/`put_chunk`/`finalize_upload`), so
  the maker layer names **zero** chunk internals. `test/architecture_invariants_test.rb` enforces it,
  scanning all of `app/` except the file layer, `app/models/user.rb` and
  `app/models/remote_manifest_chunk.rb` for `manifest_chunks|ChunkStore` and asserting the
  offending SET is empty; a new directory under `app/` is covered the day it is created. If a direct
  exception ever becomes unavoidable, update the test and this bullet together, deliberately.
- **`LibraryOutput` has four callers outside the addon system, and each is named here.** Two write
  bytes through `LibraryOutput.write_bytes!`, the `port_writable?` branch extracted from `#write`:
  - `Node::TextSave`, the one save behind the editor's Save (`FilesController#update`), the project
    README door (`Projects::ReadmesController#update`) and New text file
    (`Files::TextFilesController#create`). It also calls `enqueue_preview`.
  - `Files::RestoresController#create`, which writes an earlier git version back into the working
    tree as a pending edit.

  Two call only `LibraryOutput.enqueue_preview`, the one stat-then-enqueue, for bytes an upload door
  landed:
  - `UploadBatch#write_batch`, the multipart doors on share/s3 (`FilesController#create` and the
    build-log photo uploader, `Projects::UploadsController#create`).
  - `Files::UploadsController#update`, the presigned door on chunk_remote.

  It is still the one output path and §14d's count of the branch is still **exactly one**: `#write`
  calls `write_bytes!` too. An addon save and an editor save are the same operation — server-side
  bytes into a library file, replacing what is there, **reusing the node** — except that an addon
  save also records an `addon_files` row, which is why `write_bytes!` takes no `state:` and returns a
  bare `node_id`. **The rule for a future caller:** a door that writes bytes server-side calls
  `write_bytes!` and never spells the branch again; a door that only needs a preview re-enqueued
  calls `enqueue_preview`, which writes nothing and carries no branch; either kind is added to the
  list above in the same change. Do not add a second copy of the branch, and do not move the class to
  suit a non-addon caller. `write_bytes!` is deliberately not named `write`: two methods of that name
  on one module with different arities and return types is drift.
- **Addon bundles are served by the `addons` Kamal accessory** (`chaim354/tinkerex-addons`), not
  shipped inside the Rails image — **publishing the bundle image IS the addon deploy; Rails is never
  rebuilt.** `deploy.yml` sets `ADDON_SOURCE_URL: http://tinkerex-addons`. `Source.current` gives
  **`ADDON_SOURCE_PATH` precedence over `ADDON_SOURCE_URL`** when both are set, so a stray URL in a
  dev/test env can never make a local run hit the network. What turns production onto the accessory
  is that the PATH default is conditional: `production.rb` and `development.rb` default
  `ADDON_SOURCE_PATH` only `if ADDON_SOURCE_URL.blank?`. Make that default unconditional and PATH
  wins in production too: the accessory runs while Rails silently never calls it.
- **`ADDON_SOURCE_URL` must be blanked in `deploy.ovh.yml`** — same rule and reason as the sidecar
  URLs: otherwise OVH inherits the Unraid-only `tinkerex-addons` hostname, `Source.configured?` reads
  true, and every fetch fails instead of the gallery greying out. `test/deploy_hygiene_test.rb`
  matches `/_SIDECAR_URL\z|\AADDON_SOURCE_URL\z|\ACHUNK_REMOTE_URL\z/`; **any future accessory URL
  needs the same manual addition**, because the guard covers a naming convention, not a category.
  With the URL blanked the gallery degrades through `Registry`'s rescue rather than answering 500.
- **The addon system test is hermetic by fixture.** `test/system/addon_bundle_test.rb` reads
  `test/fixtures/addons/`, never the real bundle, so CI does not depend on a sibling checkout. The
  fixture's entry module imports a **pinned bare specifier** (`fixture-dep`, declared in its
  manifest's `pins`) and renders its exported value, so a pass proves the **merged importmap**
  resolved a bare specifier through the proxy, not merely that the entry loaded. Blanking `pins` in
  the fixture manifest turns it red.
- **The service proxy ALLOWLISTS content types, and `image/svg+xml` is deliberately NOT on it** —
  the entry most likely to be "restored", since SVG is the box generator's main output. Echoing the
  sidecar's `Content-Type` verbatim `inline` is a same-origin script-execution channel: the path is
  routed for GET and POST while boxes' `/generate` is POST-only, so a plain GET returns Werkzeug's
  405 page as `text/html` under our origin. SVG is script-capable and `nosniff` does not help it.
  Excluding it costs the generator nothing: `preview.js` reads the render with `fetch()` +
  `res.text()` and re-encodes it as a `data:` URL, and neither header affects a `fetch()` body. Two
  entries must stay INLINE: **`image/jpeg`** (`gallery.js` points an `<img src>` at this proxy for
  sample photos, via `service.url`) and **`application/json`** (`preview.js` branches on a JSON
  content-type to read a sidecar's error message). Unlisted types degrade to `octet-stream` +
  `attachment` rather than 415, so a sidecar upgrade cannot become an outage. If a bundle ever needs
  an SVG in an `<img src>`, add it back **with a `Content-Security-Policy: sandbox` response
  header**, not by relaxing the list.
- **An addon save validates its filenames at the door, backend-neutrally** —
  `Node.valid_leaf_name?` in `parse_files`, not inside any adapter. Share and S3 each refuse a
  traversing name in their own `leaf!`, but chunk_remote has no name check anywhere (the sync
  server validates the manifest and not the name, and `Node` validates `name` for presence only), so
  without the door a name like `"../../escape.txt"` becomes a live node bound for the changelog and
  every device mount. The fix is the door, never a third copy in an adapter. **The same door asks
  `Library::ReservedNames.reserved?` beside it** (§14b) for the library's reserved namespace. The
  save also pre-checks destination names (a CHECK, not a lock) so chunk_remote does not create two
  same-named siblings in one directory. `AddonDoor` (the concern every addon door includes) maps
  `UnsupportedOperation`/`FetchError`/`NotFound` **once** via `rescue_from`, as JSON with a real
  status, NOT a redirect-with-flash: the only caller is a `fetch()` that branches on `res.ok`, and
  fetch follows a 302, so an error answered like success reports "Saved." over a save that never
  happened.
- **The ctx blob is an addition; the nine legacy data attributes stay for the life of
  `api_version: "1"`.** Bundles written against both shapes are live against one host at once
  (publishing a bundle is the deploy; Rails is never rebuilt), so the host may never assume they
  moved with it. Guarded by reading both representations out of ONE rendered response and comparing
  them to each other, not to an expectation each could drift from.
- **`@maker/addon-sdk` is a host pin, and its specifier is public API.** `merged_importmap` draws
  every host pin before the addon's own, which lets a bundle import it without declaring it. The
  file behind the pin may move; the **specifier may not change while `api_version: "1"` lives** —
  every published bundle names it, and nothing in this repo would notice: the failure is an addon
  404ing in a browser against a deployment whose suite is green.
- **`initHost(ctx)` runs before the bundle is imported, and the order is the contract** — a bundle's
  top-level code runs at import time, so `host` must already be bound. An ES module is evaluated
  **once per URL per page**, so on a Turbo re-mount `initHost` builds a new `Host` while the cached
  module's top level does not re-run; a reference captured at top level (`const { files } = host`)
  keeps serving the previous, torn-down host's context and CSRF token, silently. **Read through
  `host` at call time; never capture it.**
- **A working tool is kept alive for 15 minutes after its page is left, and a bundle is never told**
  (`lib/kept_tools.js`, `addon_controller.js`, `keep_controller.js` for the Material estimate; spec
  `2026-11-24-back-button-and-kept-tools-design.md`).
  `disconnect()` detaches the live mount and suspends its host instead of ending it; `connect()`
  asks for a kept session before it initializes anything and puts the same elements back. Nothing is
  serialised, so no bundle cooperation is needed; a Turbo visit keeps the memory, a reload does not.
  Eight things not to undo:
  1. **One session per tool, never two live mounts of one bundle.** A bundle is evaluated once per
     page and its module-level state is shared by every mount, so `take` ENDS a kept session it does
     not hand back (a link naming another saved item, file or folder). The tool is the page's PATH;
     the plain URL resumes whatever the tool was last doing.
  2. **A suspended host stays BOUND** (`suspendHost`), so a debounced render or in-flight request
     finishes against its own host instead of throwing `host_not_initialized` from a timer.
     `initHost`/`resumeHost` move the binding without tearing a suspended host down; only
     `endHost(instance)` ends one, by instance, because another tool's host may be the bound one by
     then. `teardownHost` is kept for callers and is `unbind`.
  3. **A host comes back with the context it was served.** Nothing is refreshed on resume: the CSRF
     token is the same session's and the choosers are closures that still work. A half-refreshed
     host is neither the tool as it was nor a fresh one. The cost: a kept tool's folder list is as
     old as its session.
  4. **Never across accounts.** The tab outlives a sign-out, so a session records
     `ShellHelper#kept_tool_owner` and a mismatch ends it; the two Sign out forms carry
     `data-kept-tools="discard"`, which ends them all on submit.
  5. **The clock is checked on the way back, not only by the timer** — a sleeping laptop delays
     timers — and each leaving restarts the 15 minutes. At most five sessions.
  6. **A dead copy stays where the live subtree was.** Turbo clones the page for its cache as it is
     replaced, before or after `disconnect()` runs, and a snapshot with no mount target would break
     the next `connect()`; for the Material estimate the copy is what Back shows once the session
     has expired.
  7. **A page that keeps a tool takes no Turbo preview** (`tools/_resumed`, which also draws "Picked
     up where you left off. Start over"): the preview is an inert copy holding an earlier visit's
     values and flashes them before a fresh mount. `previewing()` guards both controllers too.
     `Host::LEVEL` and the capabilities are unchanged: a kept tool keeps RUNNING (OpenSCAD's viewer
     loop included), and there is no `suspend` event for bundles.
  8. **The two "Search everything" forms are Turbo visits.** The box is on every page, a tool's
     included, and a non-Turbo search loads a new document, which ends every kept tool at once. The
     forms that still load a page (upload, New folder, rename or move, pin, rescan, attach) are acts,
     not a look-up a maker leaves a tool for; the search test catches a Turbo form turned back.
  Tests: `kept_tools_test.rb` (every return is a Turbo visit, because Capybara's `visit` empties the
  memory and proves nothing) and `box_save_folder_test.rb` for the real bundle.
- **The capability map is server-side and has one definition** (`Addons::Host`) — a second copy is
  how §14d's third extension→role table happened. **Every value is a real boolean**: a missing key
  reads as `undefined` in JS and a nil as `false`, and neither is distinguishable from a deliberate
  "off". A capability is **named before it is built, answered `false`** — that is the compatibility
  mechanism that lets an addon be authored against a host level it has not met.
- **Bump `Host::LEVEL` in the same commit that flips a capability to true.** `min_host` is the only
  way an addon can say "I need this", and `api_version` **equality** cannot express it; flip without
  bumping and an addon requiring the capability cannot name the host that has it.
- **A 409 `would_replace` is a question; a 422 `name_taken` is not** — the SDK throws
  `WouldReplaceError` and `NameTakenError` as distinct classes for this, the distinction §14f draws
  server-side. Collapse them and a bundle offers an Overwrite button for a save that can never
  succeed.
- **The shipped save path is the SDK's, and its three 409 answers are proved by
  `test/system/addon_sdk_test.rb` alone.** Accepting, declining and passing no callback are three
  outcomes — re-POST with `overwrite=1`, `{cancelled: true}`, throw `WouldReplaceError` — so the
  `sdk-fixture` takes its `onReplace` answer from a `decline=` query param (as it takes `parent` and
  `fname`) and a Ruby test drives each. `test/fixtures/addons/fixture/save.js` looks like the same
  proof and is not: it is a raw-ctx duplicate of a helper the real bundles dropped, and it has
  drifted (it reads only the flat `{error: "would_replace"}` body, where `errorFrom` also reads the
  nested shape). It stays so the raw-ctx path is covered by something that runs (`manifests.json`'s
  `sdk-fixture` entry), never as evidence about shipped code. **Neither file guards the other:** an
  assertion through save.js leaves the SDK's own branch with zero assertions.
- **A save carrying `state_id` revises, and the own-file exemption covers both collision checks, not
  one.** `Tools::AddonsController#create` resolves the target through `#addon_states` (404 if it
  does not resolve, never a fallback to creating, which would file a revision as an unrelated
  design), and a collision with one of THAT item's own `AddonFile` nodes is an approved replace;
  every other collision keeps its usual answer. `owned` is a **required** parameter on both checks
  because they fail in opposite directions: `refuse_taken_names!` (picked folder, terminal 422) is
  the only check a box in a plain library folder reaches, so exempting only `resolve_placements`
  leaves the ordinary re-save a dead end; exempting only `refuse_taken_names!` lets the write land as
  a CREATE — a second live same-named node on chunk_remote, and the port's clobber refusal turning it
  back into a 422 on share/s3. An **absent OR empty** `state_id` creates: test it with `present?`,
  never `!nil?`, because a bundle rendering an empty hidden field means "no target yet".
- **That exemption is by node identity, not by `(parent, name)`** — pass `except_node_id:` to
  `User#library_name_taken?`. Skipping the query for a `(parent, name)` the state owns is a different
  rule and wrong on chunk_remote, where two live siblings can share one `(parent, name)` (a device
  push can land one, §14a): the save would rewrite the node this state does NOT own and adopt it
  into `state.files`, orphaning it. `resolve_placements`' cheaper `.key?` arm is safe only because it
  runs AFTER this one; do not reorder them.
- **A revising bundle must go on editing the box its own create made, and the save door does not say
  which one.** The exemption covers only a save that NAMES its box, so an editor that still thinks it
  is making a new box sends its second save as another create, which in a plain folder is
  `#refuse_taken_names!`'s terminal 422 against the file the first save wrote. `#create` answers
  success with a redirect, so `host.files.save`'s `data` is `{}` with no id; the boxes editor reads
  the id from the states list refreshed after the save (`findCreated`: the one new entry with this
  generator and name, else nothing adopted). **A project folder masks the gap**: the intake nudge
  vacates the picked folder, so the same save meets the answerable 409 instead. That is why
  `box_revisions_test.rb` drives save-tweak-save into the library root as well as a project folder.
  A JSON success branch on `#create` would remove the lookup but needs a `Host::LEVEL` bump and
  still leaves the fallback in the bundle, because bundles and Rails deploy separately.
- **A revision row is immutable, and `attr_readonly` is what refuses the rewrite — not the missing
  `updated_at`.** `AddonStateRevision` marks `addon_state_id`/`revision`/`data` readonly, so
  assignment, `update!` and `update_columns` all raise on a persisted row (the last with the parent
  class `ActiveRecordError`, not `ReadonlyAttributeError` — a `rescue` for one will not catch the
  other). `update_all` and raw SQL bypass it; the migration's backfill is the one legitimate writer
  that does. **`created_at` is deliberately outside the list**, so "immutable" means identity,
  number and params. Having no `updated_at` column only means a forced rewrite has no timestamp to
  bump, so it cannot look like a sanctioned save.
- **`addon_states.revision` is the current number and there is no count column**, because nothing
  deletes a revision. Add a count with the deletion, not before.
- **`addon_files.revision` is the save that last wrote that row**, stamped by
  `LibraryOutput#upsert_file!` on update as well as create. Rows earlier saves left stay (the save
  door deletes no user bytes). `AddonState#files` and `Tools::AddonsController#latest_output_folder`
  both order `revision DESC, position, id`, so `files[0]` in the states list and where a reopen
  starts PREFER the latest save's output. Prefer, not guarantee: backfilled rows tie on revision and
  keep `(position, id)` order, which can put a stale one first; and a reopen skips a trashed output
  for the newest LIVE one, which may be an earlier save's.
- **`Host::LEVEL` 3 is the whole feature detect for revising, and flipped no capability.** Revising
  is the same `library:write` door growing an optional parameter, so a capability would answer
  `true` for exactly the hosts that answer `library:write` true and carry no information.
  `min_host: 3` is how a bundle requires it. **`state:crud` stays reserved and false** and keeps its
  meaning — the direct `PATCH`/`DELETE /tools/:key/states/:id` endpoints, which this is not — so
  `host.state.revisions` gates on **`state:list`**, or it would throw on every host. The level is
  pinned in **two** places on purpose (`host_test.rb`'s ledger and the rendered-ctx literal); both
  must move at the next bump.
- **`GET /tools/:key/states` stays one entry per saved item for the life of `api_version: "1"`, and
  `revision` is an additive key on it — never a `revisions` array.** That keeps every published
  bundle working, and a revision as a second entry would turn one design back into a growing pile.
  The history is served lazily by `Tools::AddonStateRevisionsController`, **unbounded on purpose**:
  a cap without paging is §14b's silent truncation, and a bundle cannot tell a history that stops at
  N from a design saved N times. If it ever needs bounding, the fix is **paging**, not a bare limit.
- **`?state=` is a hint and answers nil; the same id at `#create` or the revisions door is a 404. Do
  not harmonise them.** An unknown, foreign or other-addon id must never 404 the tool page (a stale
  bookmark or deleted box would take the page down), while a save or history read naming one is a
  bundle bug that must not silently do something else. `AddonDoor#find_addon_state` decides nothing
  itself for that reason. The SDK's `host.launch` getter answers `{stateId: null, fileId: null,
  fileName: null, ...ctx.launch}` so a LEVEL-2 host (no `launch` key) still yields an object, which
  means dropping `stateId` from the server's hash would NOT surface as a missing value. **Keep the
  key in `addon_ctx`.**
- **Where a save starts is `Tools::AddonsController#tool_destination_node_id`: five steps, first answer
  wins, and never session or user state.** (1) `?in=` naming a live folder of the user's (New ▸
  <tool> sets it to the folder the menu was opened from); (2) `?file=`'s folder (the `?file=` bullet
  below); (3) `?state=` naming one of this tool's saved states — the folder that state's output
  lives in now, preferring its latest save's, so a reopen link starts a revision where its file is
  and `#resolve_placements`' owned arm replaces it in place; (4) the folder of the tool's most
  recent LIVE output, **mapped up to its owning project's folder** when inside one; (5) nil, the
  library root. The bundle's own "Save into" field shows this and can change it; the host decides only where
  that field begins, and there is no host destination bar. The retired global current project's
  names are forbidden by `test/architecture_invariants_test.rb`.
  **Step 4's mapping decides which refusal a same-name save meets.** The intake nudge files
  `Projects/<slug>/x.svg` into `design/` (§14f), so the raw last-output folder is the category
  folder, where a same-name save is `#refuse_taken_names!`'s terminal 422 `name_taken`. Mapped up to
  the project root, it reaches `#resolve_placements`' 409 `would_replace` — the "save as revision 2"
  offer. `test/system/box_revisions_test.rb`'s join test reaches that offer only through step 4, so
  it is the mapping's mutation check. Two spellings not to tidy: the "no output" test is
  `rows.empty?`, **never `any?`**, because `[nil]` means "the newest output is at the library root"
  and `[nil].any?` is false, which would fall through to an older output's folder; and the folder is
  a **LEFT** join, so an output at the root is still a row while a trashed folder disqualifies its
  output rather than answering a tombstone's id. Step 4 is one statement and the mapping walks the
  request's own `Library::Tree`, so `page_query_budget_test.rb` pins the page's query count constant
  in the number of saved states.
- **`?in=` is a hint exactly as `?state=` is: a String only, validated as a live folder of this
  user's, and any miss falls through to the next step — never an error.** A stale bookmark, a
  trashed folder, a file's id and another user's folder all fall through, because a link that
  outlived its folder must not take the tool down. The `is_a?(String)` check matters:
  `?in[]=a&in[]=b` arrives as an Array, and `find_by(node_id: [...])` is an IN lookup answering
  whichever row comes first. `Tools::NewMenusController#show` echoes its own `in=` into each tool
  link WITHOUT validating it, because the tool page does. The save never reads `?in=` — the bundle's
  field sends its choice as `folderNodeId`, resolved by `Tools::LibraryFolders#chosen_parent_node_id`
  — so there is no stricter door to harmonise with.
- **`?file=` is a hint exactly as `?in=` and `?state=` are: a String only, validated as a live file
  of this user's, and any miss answers nil — never an error** (host level 4,
  `Tools::AddonsController#launch_file`). A folder's id, a tombstone, a stranger's file and an
  unknown id each render the tool with `launch.fileId` null; `host.files.read`'s own 404 covers a
  file that went between the page and the read. The `is_a?(String)` check matters: `?file[]=a&file[]=b`
  is an IN lookup that resolves to a file nobody named, which the bundle would read and name its
  output after. It is also step 2 of where a save starts: the file's folder, mapped up to its owning
  project's folder as in step 4, and the ROOT is one of its answers (a file at the root starts its
  tool at the root), which is why the step lives inside `#destination_from_file_or_outputs` and not
  as a third `||` operand. The folder must be a live dir of the request's own `Library::Tree`, or
  `owning_project_folder`'s nil for a broken chain would start the tool inside a tombstone.
  `Tools::OpenWithMenusController#show` reads the same hint the same way (a String, a live file,
  `kind: "file"`) and renders its frame empty for every miss.
- **The open-with frame is lazy, and the right-click file menu deliberately has no entry for it.**
  `files/show.html.erb` points a `loading="lazy"` turbo-frame at `GET /tools/open_with?file=`, and
  the file page's own render never touches the addon registry (`addon_origin_surfaces_test.rb` pins
  zero manifest fetches for a file no addon made). Listing tools reads the registry — a manifest
  fetch over HTTP behind a 5-minute cache — so an entry in the per-row Files menu would be that read
  on every Files render, and a slow Files page on an addon-source outage. Two things not to undo:
  the route is TWO segments and sits ABOVE `tools/:key` (move it and the frame fills with a 404;
  `home_controller_test.rb`'s open_with tests catch it), and the frame carries `target="_top"`,
  because a link inside a frame navigates the frame and the tool page has no frame to answer with.
- **`fileName` travels in `launch` because `files.read` answers bytes with no name.** A bundle needs
  the name to tell `.stl` from `.obj` and to name its output, and there is no node-name-by-id
  endpoint. All three keys are always present in `addon_ctx[:launch]`, null when empty, for
  `stateId`'s reason: the SDK getter would quietly supply a dropped key's null, and only
  `addon_sdk_test.rb`'s Open-with journey goes red. `Host::LEVEL` 4 flipped no capability (the
  existing `library:read` door, pointed at a file by the host), and a tool must NOT require it
  (spec §2): a level-3 host ignores `opens`, reads both as null, and the tool still works through
  its own picker, so host and bundles can deploy in either order.
- **The file→state reverse lookup consults the registry only when the node query found a hit.**
  `AddonFile::Origin.for` makes no `Registry` call and `AddonOrigins#addon_origins_for` returns early
  when it is empty, so a library with no addon output never touches the addon source. Collapse the
  steps and an addon-source outage becomes a slow Files page for a user who never opened `/tools`.
  Pinned with a **counting** double, not a raising one: `Registry.manifests` rescues
  `StandardError` and answers `[]`, so a raising stub is swallowed and the regression passes.
- **Do not collapse `AddonFile::Origin.for`'s two statements into a join.** The join never reaches
  the `node_id` index, so its cost grows with the user's saved-state count, including on the
  ordinary all-miss path, and no query-count test can see it because it is one statement. The
  measurements are in the method's own comment.
- **The SDK refuses a non-String/non-Integer `stateId` rather than coercing it.** `String([1, 2])`
  is `"1,2"`, a valid String to `#find_addon_state`, and ActiveRecord's integer cast resolves
  `find_by(id: "15,16")` to state 15 — so a save would rename a different design, bump its revision
  and attach a file to it, silently. It is not a validation of the string (`"1abc"` casts to 1, a
  bound parameter inside both the user and addon scopes); only the shapes JS would flatten are
  refused.
- **`defaultFolder` names two different shapes, deliberately.** The raw `ctx.defaultFolder` handed
  to `mount` is a **string node id**; the server's ctx blob carries `defaultFolder: {nodeId,
  label}`. Harmless only because the SDK never exposes its copy, so **never add a
  `host.defaultFolder` accessor**: it would hand an object to every bundle that expects a string.
- **Change what fills `defaultFolder`, never its keys or shapes, for the life of
  `api_version: "1"`.** It carries `#tool_destination_node_id`'s answer in the raw string, the
  blob's `{nodeId, label}` and `defaultFolderLabel`. The bundles read nothing
  else of the host's (no `.current-project select`, `current_project`, `project_id`, or host DOM —
  as checked once against `chaim354/tinkerex-addons`), which is why a change of default needs no bundle
  release. Changing a name or shape makes it a coordinated two-repo move.
- **An edge param's option reads `"{letter} — {description}"` and carries the bare letter as its
  value.** boxes.py's edge choices are single letters (`top_edge` offers sixteen), meaningless on
  their own; `sidecar/boxes/app.py`'s `_choice_labels` advertises the description map per param as
  **`choice_labels`** (from `ArgparseEdgeType`'s `names`) and `fields.js` composes the text. Three
  things not to undo: the label is **display only** — boxes.py parses the letter and `paramValues`
  reads `el.value`, so a label in the VALUE 422s every render; **`choices` stays the authority on
  the set and its order**; and **an absent map falls through to the bare value** — it is absent for
  ordinary enums (`FingerJoint_style`, `Lid_style`) and for older sidecars, so a bundle that assumes
  it renders `"rectangular — undefined"` mid-rollout. Key on the argparse TYPE carrying a `names`
  map, **never on a list of param names**: ten dests are edge-typed in the pinned boxes.py.
- **A sidecar's error never runs through the host's error table.** A sidecar answers **prose** in its
  `error` key, not a code, so `errorFrom` would put the message in `.code` and filler in `.message`,
  and a non-JSON body (Werkzeug's HTML 405, the proxy's body-less 404) would be lost in a failing
  `res.json()`. `service.*` raises `ServiceError`, built from the status and the raw text.
- **A garbage OpenSCAD parameter value renders successfully with the default geometry, so the
  sidecar refuses it, and there is exactly one copy of that check.** OpenSCAD's `parameterSet`
  silently ignores a value it cannot parse (`{"cols": "))("}` comes back 200), so a pass-through
  turns a typo into a default-sized model saved to the library. `sidecar/openscad/coerce.py` checks
  every value against the schema `schema.py` derived from the same source and **refuses** what will
  not coerce. It lives in the sidecar, not Rails, because a browser bundle cannot call a Rails
  service object, and a second copy on one caller's path only is this repo's recorded failure shape.
  Four rules travel with it: **`choices` beats `type`** (schema.py's TRAP 3 — an enum's declared
  type is the type of its values); the bool mapping is an **allowlist**, never a framework boolean
  cast, which maps everything outside its false-list to `true`; **min/max are NOT enforced**,
  because OpenSCAD honours an out-of-range number rather than ignoring it, so refusing adds false
  rejections and prevents nothing; and messages are **truncated** so a pasted value cannot become
  the message.
- **The sidecar answers 422 for two different things, and only `code: "invalid_params"` tells them
  apart.** An unparseable `.scad` and a refused value are both 422 but need different UI: a refused
  value returns as a form error with the user's entries kept; a broken source sends the user back to
  the catalog. The consumer of that distinction is a bundle, so **branch on the `code`, never on the
  prose** — the prose is a sentence a sidecar release can reword with nothing downstream rebuilt.
  The SDK does not branch for you: `service.*` raises `ServiceError` from the status and raw text
  (bullet above), so a bundle reads `code` out of the body itself.
- **The SDK rejects a `.`, `..` or empty path segment rather than encoding it** —
  `encodeURIComponent("..")` is `".."`, so the browser normalizes the path before sending and the
  request misroutes silently past the route the server guards. Same rule as §14a's `key_for` and
  `validate_asset_path!`: **reject, never normalize.** **The service name gets the same refusal**,
  and additionally rejects a `/` outright rather than splitting it, because `:service` is one Rails
  segment matched verbatim against the manifest's `services` list, so `"a/b"` cannot name a service
  on any host. Only `.`, `..` and `""` survive `encodeURIComponent`; `\`, `#`, `?`, `%` need no
  clause. Proven in a browser (`addon_sdk_test.rb`), because the normalization is the URL parser's
  and no server-side test can observe it.
- **`service.post` sends a JSON body, and a `FormData` is not an equivalent spelling.**
  multipart/form-data serialization normalizes every text entry's newlines to CRLF inside the
  browser, after `append` returns, so an LF-clean `<textarea>` value reaches the sidecar with CRLF
  (boxes.py's TrayLayout then renders the wrong tray), with no bundle-side fix and nothing reporting
  it. `append` also stringifies a nested value to `"[object Object]"`, and `{generator, params: {…}}`
  is the shape of every real sidecar call. The server end wants JSON: `ServiceProxy#call` re-emits
  `params` as a JSON body because Flask's `request.get_json(force=True)` cannot read a form body. A
  unit test cannot see this; it is pinned in a real browser by `addon_sdk_test.rb`, asserting on
  **what the proxy RECEIVED** (`FakeServiceProxy#calls`).
- **`wrap_parameters format: []` in `AddonDoor` is load-bearing for the service proxy.** Rails 8
  defaults `wrap_parameters format: [:json]` in the framework, not in an initializer here, so
  grepping `config/` finds nothing. ParamsWrapper merges a complete duplicate of a JSON body under a
  controller-derived key into `request.request_parameters`, which is verbatim what
  `Tools::AddonServicesController` forwards to the sidecar: a doubled request body on every render,
  which boxes.py tolerates, so nothing would report it.
- **`service.url` shares one URL builder with `get`/`post`, and that is the safety argument.** It
  hands a raw string to an attribute the browser dereferences, so there is no request for a server
  guard to inspect; a builder skipping `encodeServiceName` / `encodePathSegments` would reopen the
  traversal hole. Hence `_serviceUrl`, shared by all three. It exists because `get` performs the
  request and resolves a `Response`, which cannot feed an `<img src>`; fetch-and-objectURL defeats
  `loading="lazy"` across a tile grid and leaks a blob per card. The proxy's `image/jpeg` entry is
  for this call site.
- **An abort is rethrown verbatim and must never become `ServiceUnavailableError`** — that class
  means "retry later", which is a lie about a request the bundle cancelled, and would make a
  superseded render paint an error banner. **The condition is `init.signal?.aborted`, NOT
  `err.name === "AbortError"`**: `abort(reason)` makes fetch reject with THAT reason (a plain
  `Error`), so the name test silently fails for a caller that passes a reason.
- **A `service_timeouts` value above `ADDON_SERVICE_MAX_TIMEOUT` gets the cap, not an error** — the
  manifest is versioned independently of this host, so refusing would take a working addon down on a
  deploy that merely lowered the ceiling. The cap is applied at the point of use
  (`ServiceProxy.read_timeout_for`), **not** in `Registry`, so lowering it does not wait out the
  manifest cache. `Registry` records what was asked for, filtered to **positive Integers per
  entry**: a `"90"` string is not coerced, and a `0` is read by Net::HTTP as "give up immediately",
  taking the sidecar down. **The ceiling exists because the proxy is synchronous**: it holds a Puma
  thread for the whole round trip and production runs `RAILS_MAX_THREADS: 16` on one worker, so 16
  concurrent renders at the cap occupy every thread and queue the addon page itself. Raising it
  raises worst-case head-of-line blocking; a genuinely long render needs an async job, which spec §13
  lists as **not reserved** (no capability name), so a bigger number is not a substitute.
- **A `states_key` pointing at another addon requires a mutual declaration** — the claimant names
  the target, the target names the claimant back in `shares_states_with`, **and the target must
  itself be a valid addon** (`build` succeeds on it), or a rejected entry confers a grant nobody can
  audit. Anything else is SKIPPED, **including a claim on an addon absent from the index** (otherwise
  a typo reserves a namespace that collides the day the real addon ships). The check lives in
  `Registry.all`, **not `build`**, because it concerns a PAIR of manifests. The skip is reported via
  `Registry.problems` like any other. **It is NOT recursive:** a target skipped by this same check
  still confers a grant. That is intended — the target still wrote `shares_states_with` itself, and
  **consent**, not gallery visibility, is what is enforced.
- **That refusal must SKIP, not grey out — the opposite choice from `min_host`.** No action in any
  addon door (`AddonDoor`) gates on `available?`; every reader of it is cosmetic: the gallery card
  (`app/views/tools/home/index.html.erb`), the addon page, which draws `unavailable_reason` instead of
  mounting the bundle (`app/views/tools/addons/show.html.erb`), the New menu's list
  (`Tools::NewMenusController`) and the pin door's refusal (`Tools::PinsController`). A
  listed-but-unavailable addon is still `Registry.find`-able, still resolves through `load_addon`,
  and still serves `@addon.states_key` from the states list and `#create`. Greying an unreciprocated
  claim out would look closed while leaving the hole open. Do not harmonise the two.
- **The manifest's `icon` is required and never drawn.** The interface draws no emoji
  (design-system.md rule 13), so the gallery draws a monogram tile from the title
  (`tools/home/_addon_mark`) and the addon page's h1 is the title alone. It stays in
  `Registry::REQUIRED` because every published bundle sends it and dropping a required key is a
  contract change. `test/no_emoji_test.rb` cannot see manifest data, so `tools_gallery_test.rb`
  renders the gallery over emoji icons and refuses any in the page.
- **`Addon#available?` has real answers, and the gallery shows a reason rather than a fixed
  sentence.** A too-new addon (`min_host`) is still **built** and still **listed**: an addon that
  silently never appears reads as a broken deploy rather than a version floor, and a fixed "Not
  configured on this deployment" sends an operator to check env vars that are fine.
- **A non-Integer `min_host` is ignored, not coerced.** `"2".to_i` is 2, which would honour a value a
  JSON manifest should not contain. Ignoring it leaves the addon **available** — the failure an
  operator can diagnose, rather than one that makes an addon vanish.
- **Exactly one declared permission is checked — `library:read`, by `Tools::AddonFilesController` —
  and it is declaration consistency, not containment.** Every other name is displayed only.
  `states_key` is not an inter-addon boundary either: a bundle runs same-origin in the session and
  can call another addon's `/tools/<key>/states` or `/tools/<key>/file/<id>` directly, so the mutual
  declaration only stops a manifest redirecting **its own saves** into another addon's namespace by
  declaration alone. Do not describe any of it as a boundary (spec §8.1). What the one check buys is
  that an addon which reads the library must SAY SO where the operator reads at publish time — its
  gallery card's Permissions dialog (the card's right-click menu) and its own page. **Do not add
  enforcement for the rest without the finished vocabulary:** `data:read:<addon>/<collection>` does
  not exist yet, and `service:<name>` must reconcile with today's `services` key.
- **The permission vocabulary has one definition** (`Addons::Permissions`), distinct from
  `Host::CAPABILITIES` — a capability is what the host CAN do, a permission is what an addon SAYS it
  wants, and they already diverge (`state` / `project:read` here against `state:list` / `state:crud`
  / `project:current` there). **An unknown name falls back to its own raw spelling** rather than
  rendering blank: a card that understates what an addon asked for is worse than one showing a
  developer-facing string.
- **`rescue_from FileLayer::NotFound` in `AddonDoor` is reachable on share/s3 only, through one
  cause: the TOCTOU.** A stale or foreign `parent_node_id` resolves to `nil` = the library ROOT in
  `chosen_parent_node_id` before any port call, so that save answers 302 and succeeds
  (`docs/addon-api-v1.md` §5 carries the author-facing consequence). Output names the scan can never
  observe (§14b's `observable!` set) are refused earlier, at the door, by
  `Library::ReservedNames.reserved?` in `#parse_files`, on every backend. What remains is a
  destination folder tombstoned between `chosen_parent_node_id`'s lookup and the port write — a real
  window on share/s3, where `Library::ScanJob` tombstones a folder removed on the NAS. Its message
  still names the reserved-name cause too, deliberately: do not trim a user-facing sentence on an
  unreachability argument you have not probed.
- **A file's content never crosses the wire as a bare multipart text field, and the save door's two
  shapes are safe for two different reasons.** Multipart serialization rewrites every TEXT entry's
  newlines to CRLF inside the browser (the `service.post` defect above, one door over). A string
  `body` rides inside the JSON `files` field, where JSON escaping means the serializer never sees a
  newline; a binary body rides as a `parts[fN]` FILE part, which is transmitted verbatim because it
  is not text. Understand both before adding a third shape: "just append the body" is neither, and
  would silently corrupt every G-code, CSV, `.scad` and SVG an addon writes. Pinned in a real browser
  (`addon_sdk_test.rb` renders `<LF>`/`<CR>` explicitly, because Capybara normalizes whitespace).
- **The JSON `files` array is the ordered manifest for both shapes; a part is referenced, never
  listed separately.** Order is load-bearing (`AddonFile#position`, and `placements[i]` pairs a file
  with its resolved destination), and two collections have no ordering rule. **The NAME always
  comes from the JSON entry, never from the part's own `filename`** — one source, so
  `valid_leaf_name?` + `ReservedNames` cover both shapes with no second copy. **The CONTENT TYPE is
  the opposite: from the PART, never guessed from the name** (spec §6.1).
- **A `part` is looked up inside `parts[…]` and must be an `UploadedFile`.** The key is
  client-supplied and indexes a params hash: at the top level `part: "name"` resolves to the state's
  own name — a String, which answers `#size` in CHARACTERS (mis-measuring the cap) and has no
  `#read` (a 500). Both halves are needed: the namespace alone is what refuses a real upload posted
  under some other top-level key.
- **`ADDON_SAVE_MAX_FILES`/`ADDON_SAVE_MAX_BYTES` default to 8 and 4_000_000 and are per-request.**
  Bytes is a TOTAL across the save, not per file; making it per-file would loosen the rule. Sources
  are SIZED before any is READ, so an oversized part never enters the heap. A garbage value falls
  back to the default, never to 0: `"four".to_i` is 0, and a 0 cap refuses every save. **The two
  wire shapes hit different Rack limits:** a url-encoded body dies at
  `RACK_QUERY_PARSER_BYTESIZE_LIMIT` (4 MiB) as a bare 400 before the action runs, while multipart
  is bound by `RACK_MULTIPART_PARSER_BYTESIZE_LIMIT` (10 GiB; both rack 3.2.x defaults), including the JSON `files` field
  inside it. So a raised cap means something to the SDK (always multipart) and nothing to a
  hand-rolled url-encoded POST.
- **`GET /tools/:key/file/:node_id` is always `application/octet-stream` + `attachment`, whatever
  the file is, and there is deliberately no byte-URL helper.** Its only caller is
  `host.files.read`, a `fetch` reading `.arrayBuffer()`, which neither header affects, so this
  removes the inline case entirely rather than re-deriving `FileDelivery::SAFE_INLINE_TYPES`.
  Serving Marcel's type breaks it: a `.js` comes back `text/javascript`, `verify_same_origin_request`
  (an `append_after_action` on any non-XHR JavaScript response; `fetch` sets no `X-Requested-With`)
  raises `InvalidCrossOriginRequest`, and the addon gets a 422 HTML page instead of its bytes.
  **`skip_forgery_protection` is the WORSE fix**: the asset door can afford it because its body is
  the same static bundle for every viewer, but this body is a USER'S OWN FILE, and a third-party
  `<script src>` would execute it in the attacker's origin and read it out. Octet-stream + `nosniff`
  makes that structurally impossible with no list of script-capable types to keep current (§14b's
  skip-list blind spot). `Files::BlobsController#show` still serves Marcel's type and has the same
  latent shape; out of scope, recorded. A URL here cannot back an `<img src>`, which is why
  `host.files.blobUrl` does not exist and must not be added. Delivery is consumed as
  `FileDelivery#deliver_file` consumes it — all three variants, **no `else`** (§14a) — but this
  endpoint keeps its OWN copy of that `case`, because it overrides type and disposition
  unconditionally, which the shared concern's policy must never do. On s3 the `Redirect` is
  cross-origin, so the bucket's CORS must allow this origin; streaming through Rails instead is what
  §15 forbids.
- **That endpoint's `NotFound` is rescued in the action, not left to the class-level arm.** The class
  arm answers 422 "Your library refused that write." — right for the save door, a lie on a read
  (same shape as `Files::GeometriesController#show` rescuing `RecordNotFound` locally, §14h). One
  404 for four causes (unknown id, a stranger's, a tombstone, a directory), so the endpoint cannot
  report which node ids are real.
- **The `current_user` scope on the file door is the real guard, and a test using a real adapter
  cannot see it.** All three adapters re-scope inside `live_node!`, so deleting the controller's
  scope still answers 404 from the port and the obvious test passes over a deleted guard. The port's
  contract lets an adapter trust that the CALLER has authorized the request, so the guard must be
  pinned with a port double that does (`PermissiveDownloadPort`).
- **File-picker extension filtering is client-side, and folders are never filtered.**
  `/library/children` already answers one bounded folder, so a server-side filter buys no round trips
  and costs a second definition of the extension vocabulary on an endpoint the form-field chooser
  shares (§14d's one-vocabulary rule). Filtering folders would hide the path TO a matching file. A
  malformed `extensions` filters NOTHING rather than everything — an addon's typo must not present an
  empty picker. It is a convenience for the human, never a restriction on the addon: a bundle can
  pass any node id to `read`.
- **`pickFile` resolves `null` for cancel, and file mode has no "chose the root" answer** — a
  directory is never a valid selection there, so `null` has exactly one meaning, unlike
  `pickFolder`'s `{nodeId: ""}`. Both halves are driven in a browser, because a picker that hung also
  renders nothing.
