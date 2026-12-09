# Invariants — addons and GPL sidecars (CLAUDE.md §14c)

> **This is CLAUDE.md's §14c, moved out of the always-loaded file on 2026-08-25.** It is *area*
> knowledge: it binds hard when you are in `app/services/maker/addons/`, `app/controllers/tools/`,
> `sidecar/`, or anything the addon SDK serves — and not at all otherwise. It was being paid for on
> every session and needed on few. **The rules did not change and nothing was dropped.**
>
> **The `§14c` anchor still exists in CLAUDE.md and code still cites it** — a citation resolves to
> the stub there, which points here. Same for every `§14c` in a code comment.
>
> Read this file *before* editing an addon, a sidecar, the SDK, or the save door. Every line below
> cost a real bug; `docs/STATUS.md` has the full story for any of them.

- **Two sidecars exist, both GPL invoked ONLY over HTTP, never linked** (§9): `sidecar/boxes`
  (GPL-3.0) and `sidecar/openscad` (GPL-2.0). **Three facts are guarded by
  `test/deploy_hygiene_test.rb` rather than memory** — the first two were real shipped bugs,
  and all three live in files the Rails process never loads, so no other test can see them:
  1. **`/sidecar/` is in `.dockerignore`** — the Rails `Dockerfile` does `COPY . .`, so
     without it the copyleft trees are baked into the **permissive** app image. Never
     imported or executed, but *shipped*, which is exactly what §9 exists to prevent.
  2. **Each sidecar's URL env var must be EXPLICITLY BLANKED in `deploy.ovh.yml`** — the
     accessories run on the Unraid host and Kamal **deep-merges** `env.clear`, so the OVH
     overlay otherwise inherits an Unraid-only hostname, the addon reports itself available,
     and every call fails — strictly worse than greying out.
  3. **Each GPL sidecar image must carry its own licence text INSIDE it** — we build and push
     these to a registry, which is redistribution.
  The guard is **directory-driven, not a hard-coded pair**, so a third sidecar is covered the
  day it appears — and it asserts *two* things, because a "has a LICENSE beside it" discovery
  filter silently skipped the **worse** case: a sidecar whose author never committed a
  `LICENSE` at all was invisible to the guard written to catch exactly that. Found by
  planting a synthetic sidecar and watching the test stay green, not by reading it.
- **`Tinkerex::Sidecars` IS THE ONE DEFINITION OF A SIDECAR AND ITS NINE TOUCHPOINTS, AND THE
  GENERATOR INSERTS ITS SNIPPETS — never a template of its own.** `bin/rails generate sidecar`,
  `sidecars:check` (which `bin/publish-sidecar` runs first) and `test/sidecar_hygiene_test.rb` all ask
  `lib/tinkerex/sidecars.rb`, so "complete" cannot mean two things; the env name is still
  `Services.env_key_for`'s, never a second spelling. Four things not to undo:
  1. **The six `# bin/rails generate sidecar inserts …` marker comments stay**, each exactly once, in
     `deploy.yml` (×2), `deploy.ovh.yml`, `docker-compose.yml` (×2) and `docker-compose.build.yml`.
     They look like litter; without one the generator refuses before writing anything, and
     `bin/rails destroy` reverses by removing the EXACT text it inserted, so a hand-tidied insert is
     left behind.
  2. **A sidecar's URL stays EXPLICIT per deployment — no `http://tinkerex-<name>:8000` fallback when
     unset.** A convention reads every declared service as "available" before its accessory exists,
     and on OVH (no accessories) every call would fail instead of greying out — the deep-merge bug
     above from a new direction. The price kept: a NEW sidecar needs the three app legs redeployed,
     which `bin/publish-sidecar` prints on a first boot.
  3. **`Sidecars.valid_name?` asks Psych whether YAML keeps the name as itself.** Every snippet makes
     it a bare key, and YAML 1.1 reads `no:`/`on:`/`null:` as `false:`/`true:`/`nil:`, so such a
     sidecar's touchpoints could never match — `[a-z][a-z0-9-]*` alone admits them.
  4. **`generators` stays in `config.autoload_lib`'s `ignore:`.** Production eager-loads `lib/`, and
     a generator is not server code (`Rails::Generators` is not loaded there, and the constant is not
     the one Zeitwerk expects at its path) — a boot crash. `bin/rails zeitwerk:check` says so.
- **A BUNDLED THIRD-PARTY `.scad` MUST CARRY ITS OWN LICENCE, AND THAT IS GUARDED IN RUBY BECAUSE
  `bin/ci` DOES NOT RUN pytest.** `sidecar/openscad/catalog/` redistributes other people's designs
  inside an image we push, so §9 binds per FILE, not per repo — and the catalog's own `NOTICE`
  records why: of four candidates, **two declared a different (more restrictive) licence in their
  own header than their repo's `LICENSE` file did**, one of them NonCommercial. *Read the file, not
  the repo.* `sidecar/openscad/tests/test_catalog.py` checks this thoroughly — and **none of
  `bin/ci`'s gates runs it** (seven when this was written, eight since `test-app` landed
  2026-08-19 — the count moves, the fact that none of them is pytest does not), so until
  2026-08-12 the only licence guard that actually
  EXECUTED was `openscad_controller_test.rb`'s per-tile assertion, which died with that controller.
  Its replacement is in **`test/deploy_hygiene_test.rb`** (directory-driven over
  `sidecar/*/catalog/catalog.json`): every entry has a licence, an attribution and a pinned commit;
  no forbidden term (NC/SA/GPL); every `.scad` on disk is listed; every listed file and ref appears
  in `NOTICE`. It guards the **DATA, upstream of every renderer** — a catalogued file with no
  licence makes the display correct and empty — and it is mutation-checked four ways, including the
  lowercased-needle bug the Python original shipped with (`"-NC" in "cc-by-nc-sa-4.0"` is false).
  **The DISPLAY half is now the bundles repo's obligation** (`chaim354/tinkerex-addons`): the
  OpenSCAD UI is a bundle, `GET /generators` hands it `license`/`attribution`/`source_url` per
  entry, and nothing in THIS repo can assert that a tile paints them. That was a deliberate choice
  over vendoring the bundle into `test/fixtures/addons/` — the vendored `boxes` copy has **no sync
  guard on this side**, so a licence assertion against a stale snapshot would go green while the
  live bundle dropped the line, which is the worst possible failure for a compliance check.
- **Addons are manifest-driven, not listed in this repo.** `Maker::Addons::Registry` builds
  `Addon`s from manifests fetched by `Maker::Addons::Source` and caches the index (`CACHE_KEY`,
  5-minute `TTL`) **when the source says it may — `Source#cacheable?`, the source's own answer and
  not a class check, exactly as the two asset paths ask it.** Over HTTP that is true, so
  republishing a bundle *is* the deploy and takes up to the TTL to be noticed; the dev/test
  `Source::Local` answers false and is re-read every time, so an author's manifest edit is visible
  immediately. Honouring it for assets only was the bug: bundle bytes went fresh against a manifest
  five minutes old, which is worse than uniform staleness, because the half that updates makes you
  believe the other half did. Three refusals matter: a manifest
  missing a `REQUIRED` key or declaring an `api_version` other than `Registry::API_VERSION` is
  **skipped, not raised on** — one bad addon must never take `/tools` down (the `api_version` arm
  is mutation-checked); and a source outage returns `[]` for **that request only**, because the
  `rescue` sits **outside** `Rails.cache.fetch` — inside, a two-second blip greys every addon out
  for the whole TTL (also mutation-checked, and only against a real `MemoryStore`: the suite's
  default `:null_store` can't observe caching at all — same shape as §14e's rate-limiting note).
  **The skip is REPORTED, never silent, and reporting changes nothing that is served.**
  `Registry.problem_with` is the ONE definition of why `build` refuses a manifest, and
  `Registry.problems` reports it with the two whole-index problems (an unreciprocated `states_key`;
  a duplicate key, reported but still served) in three places: `bin/rails "addons:check[PATH]"`
  (`Maker::Addons::Check`, which adds the on-disk checks — `key` a single path segment, refused
  BEFORE any join and refused there rather than in Registry, which would change what production
  serves; `/tools/<key>` asked of the ROUTER (`recognize_path`), never a reserved-name list, since
  `a.b` splits into a format and `new_menu` is shadowed; `<key>/`, `entry` and `pins` present, NUL-free, and resolving INSIDE PATH by realpath on
  both sides, because the addons image copies a symlink as a symlink and one pointing out dangles —
  and exits 1 naming each problem — what tinkerex-addons' `bin/publish` runs); a notice on `/tools` in
  development and test only, never production, where the cards are read by the maker; and one
  `Rails.logger.warn` per problem per `Registry.all` call, i.e. per request, in every environment.
- **ONE generic surface serves EVERY addon, with NO EXCEPTIONS LEFT** — `Tools::AddonsController`
  (shell / save) and its `Tools::Addon*Controller` doors (asset / service / states / file), which is why a new addon needs no Rails redeploy.
  `generators`, `boxes` and — last, 2026-08-12 — `openscad` have all migrated:
  `Tools::OpenscadController`, its five views, its five hand-written routes, `OpenscadClient` and
  the hardcoded gallery card are **gone**. Any statement elsewhere that qualifies this rule
  ("except openscad", "the last bespoke addon surface") is stale — the gallery is now
  manifest-only, guarded by a CARD COUNT in `home_controller_test.rb`, which is the only assertion
  shape that can see a card the `@addons` loop did not produce.
  **Route order is still load-bearing, but its justification changed**: `tools/:key` matches any
  two-segment `/tools/*` path and shadows any such route declared after it. It no longer protects a
  live sibling — there are none — so the ordering is now kept for the NEXT two-segment `/tools/*`
  route somebody adds, and `config/routes.rb` says exactly that. The mutation check is kept as the
  evidence precisely because it can no longer be re-run here: moving `tools/:key` above
  `resources :boxes`, while boxes still had its own block, took `boxes_controller_test.rb` from
  green to 12 failures + 2 errors. It does **not** collide with `tools/addon_states/:id/params`
  (four segments; Rails requires a segment-count match) — an earlier draft of the routes comment
  claimed it did and was verified false via `Rails.application.routes.recognize_path`.
- **A BUILT-IN TOOL'S KEY IS RESERVED (`Registry::RESERVED_KEYS`, 2026-11-22).** `material` is
  routed above `tools/:key`, so an addon keyed it would be shadowed silently; `calculator` is the
  calculator's pin key. `problem_with` refuses both, so the skip is reported like any other problem.
- **AN ADDON DECLARING A SERVICE THIS DEPLOYMENT HAS NO URL FOR GREYS OUT, NAMING THE SERVICE** (the
  maker's sentence; since F, 2026-10-13, the ENV VAR is named in Help's operator section and
  `docs/INSTALL.md`, not on the card). This is a REGRESSION the openscad retirement would otherwise have shipped: the
  hardcoded gallery card greyed itself out on `OpenscadClient.configured?` — an env check living in
  a view — so deleting the card deleted the only thing that asked before rendering, and a
  deployment without the accessory would show an ENABLED tile whose bundle 404s on its first
  `host.service.*` call. `boxes` already had the same latent hole, unobserved only because every
  leg serving addons happens to set `BOXES_SIDECAR_URL`. It is the second arm of
  `Addon#unavailable_reason`, after `min_host` — the host level wins when both are wrong, because
  on a host that cannot run the addon at all "go and set a sidecar URL" is advice that will not
  help. **`Maker::Addons::Services` owns the env-name derivation, once**, because
  `Tools::AddonServicesController#sidecar_url_for` needs the same answer and a second
  `"#{name.upcase}_SIDECAR_URL"` is a string that drifts silently — get it wrong and the lookup
  returns nil, which reads as "not deployed". The manifest-vs-ENV split (spec §4.1) is untouched:
  the **declaration** check stays in the controller because that is the per-addon SSRF guard, and
  only the deployment-wide lookup is shared. A **blank** counts as unconfigured — Kamal's
  `env.clear` blanks rather than removes, which is exactly the shape OVH has. Cosmetic only:
  no addon door under `Tools::` gates on `available?`, so a greyed addon stays reachable by URL —
  where its page shows the card's sentence in place of the bundle (2026-11-02), while every door
  behind it still answers. Do not read this as an access control.
- **Asset paths are REJECTED, never normalized** (§14a's `key_for` rule) — one guard,
  `Source.validate_asset_path!`, shared by the HTTP and local (`Source::Local`, dev/test)
  backends. The controller-level traversal test passed under mutation until the fake was seeded
  with a file the traversal would actually *reach*: asserting only a 404 proved nothing, because
  "refused" and "not found" both produce one. `Source::Local`'s own test had the same false-green
  shape one layer down — `Pathname#join` doesn't sanitize `..` the way a URL does, so a made-up
  escape target just happened not to exist on disk; the fix plants a real file outside the source
  root and proves it unreachable, not coincidentally missing.
- **`skip_forgery_protection only: :show` on `Tools::AddonAssetsController`** — needed because `verify_same_origin_request`
  (an `append_after_action`, not skipped by this) fires unconditionally on any non-XHR JS
  response, which is exactly what a `<script type="module" src>` load looks like; skipping the
  `verify_authenticity_token` before_action is what stops the request from ever being marked for
  that check, since marking only happens there. On a GET-only action the CSRF-token check itself
  was already a no-op (GET is exempt), so the skip's sole practical effect is disabling that
  cross-origin-JS guard. Residual, stated plainly: the endpoint stays behind `authenticate_user!`,
  so a cross-origin `<script src>` remains a login-state / addon-inventory oracle (200 vs 404 via
  `onload`/`onerror`, no response bytes leak). Whether to close that residual is a product
  decision, not one this comment makes.
- **Each save writes ONE file — its output.** The `.params.json` beside it is gone: it was
  **write-only** (`Maker::AddonState#data` already recorded the params and every reader went
  there). Params are now served by `Tools::AddonParamsController` — **one** route for all
  addons, because `AddonState` is addon-agnostic — and the download serves the whole `data`
  hash, not `data["params"]`, which is byte-identical to the removed file. Files already
  written were **left in place** (ordinary library files a user may have renamed or attached;
  a migration must not delete user bytes).
- **`Maker::Addons::LibraryOutput` is the ONE output path**, backend-neutral on
  `port_writable?`. It reaches chunk-family storage entirely through port verbs now —
  `begin_upload`/`put_chunk`/`finalize_upload` — so the phase-1 decoupling proof is **"no hits, full
  stop"**:
  `grep -rn "manifest_chunks\|ChunkStore" $(find app -type d -name maker) --include='*.rb' | grep -v ':[0-9]*: *#'`
  The `grep -v` is load-bearing, not noise — without it the check reports comments that
  *describe* the removed coupling. **A proof that cries wolf gets ignored.** So is the `find`:
  it must cover **every** `app/**/maker` directory (six today), not three, and **`grep -r` does
  not honour `**`** — spelling the set out named `services`/`models`/`jobs` and silently skipped
  `app/controllers/v1/maker` (14 files) and `app/models/concerns/maker` (1).
  **`test/architecture_invariants_test.rb` now RUNS this and DERIVES the directory set from the
  tree** (`%w[app/**/maker]`) rather than repeating the list, asserting the offending set is
  *empty* — so the claim can no longer drift the way it did before: it read "no hits" for months
  after the addon framework made the true answer one (`library_output.rb`'s own direct
  `Storage::ChunkStore#put` call, the one sanctioned exception between the phase-1 decoupling and
  Arc B), and it would have gone on reading "exactly one, and it is library_output.rb" indefinitely
  had Arc B Task 2 not driven the count back to zero by giving `put_chunk` a port-verb
  implementation on `FileLayer::ChunkRemote` (§14a; the embedded adapter had one too, and
  went with the engine). A NEW
  `app/<x>/maker/` is covered the day it is created. Change the code and the test tells you; if a
  new direct exception ever becomes genuinely unavoidable, update the test and this bullet
  together, deliberately.
- **IT HAS FOUR CALLERS OUTSIDE THE ADDON SYSTEM, EVERY ONE NAMED HERE RATHER THAN LEFT SILENT.**
  This bullet named one, the editor's Save, and was already stale before F-S21-2 (2026-10-19)
  added two more. Two of the four write bytes through `LibraryOutput.write_bytes!`, the
  `port_writable?` branch extracted out of `#write` **in place**:
  - `Maker::TextSave`, the one save behind the editor's Save (`FilesController#update`,
    `tinkerex#178`), the project README door (`Projects::ReadmesController#update`) and New text
    file (`Files::TextFilesController#create`). It also calls `enqueue_preview` for the save.
  - `Files::RestoresController#create`, which writes an earlier git version back into the working tree as
    a pending edit.

  The other two call only `LibraryOutput.enqueue_preview`, the one stat-then-enqueue, for bytes an
  upload door landed rather than this module:
  - `UploadBatch#write_batch`, the multipart doors on share/s3 (`FilesController#create` and the
    build-log photo uploader, `Projects::UploadsController#create`).
  - `Files::UploadsController#update`, the presigned door on chunk_remote, whose bytes the browser
    PUT straight to storage.

  It is still the ONE output path and §14d's count of that branch is still **exactly one**:
  `#write` calls `write_bytes!` too, so there is genuinely one copy, and an addon save and an
  editor save are the same operation seen twice — server-side bytes into a library file, replacing
  what is there, **reusing the node**. The only difference is that an addon save additionally
  records a `maker_addon_files` row, which is why `write_bytes!` takes no `state:` and returns a
  bare `node_id`. **THE RULE A FUTURE CALLER FOLLOWS:** a door that writes bytes server-side calls
  `write_bytes!` and never spells the branch again; a door that only needs a preview re-enqueued
  calls `enqueue_preview`, which writes nothing to the library and carries no `port_writable?`
  branch, so §14d's count stays one either way; and either kind of caller is added to the list
  above in the same change. **A second copy of the branch was refused, and so was moving the
  class**: relocating it to suit a non-addon caller would put both this bullet's claim and §14d's
  count in question to save an awkward namespace. **An invariant that silently acquires an
  exception is worse than one that names it** — which is what this bullet is. `write_bytes!` is
  deliberately not called `write`: two methods of that name on one module, with different arities
  and different return types, is the drift this repo names services to end.
- **Addon bundles are served by the `addons` Kamal accessory** (`chaim354/tinkerex-addons`), not
  shipped inside the Rails image — **publishing the bundle image IS the addon deploy; Rails is
  never rebuilt.** `deploy.yml` sets `ADDON_SOURCE_URL: http://tinkerex-addons`. Read the
  precedence carefully, because the obvious story is backwards: `Source.current` gives
  **`ADDON_SOURCE_PATH` precedence over `ADDON_SOURCE_URL`** when both are set (the safer
  failure mode — a stray URL left in a dev/test env can never make a local run hit the network
  by surprise). What actually turns production onto the accessory is that **the PATH default
  itself is conditional**: both `production.rb` and `development.rb` only default
  `ADDON_SOURCE_PATH` `if ADDON_SOURCE_URL.blank?`, so PATH is never set alongside a real URL.
  An *unconditional* PATH default would leave PATH always set in production too — and since PATH
  wins whenever both are present, the accessory would run and answer requests while Rails
  silently never called it. That conditional default, not a URL-beats-PATH rule, is the whole
  cutover.
- **`ADDON_SOURCE_URL` MUST be blanked in `deploy.ovh.yml`** — same rule, same reason, as the two
  sidecar URLs above: Kamal deep-merges `env.clear`, so OVH would otherwise inherit the
  Unraid-only `tinkerex-addons` hostname, `Source.configured?` would read true, and every fetch
  would fail instead of the gallery merely greying out. It does **not** match the `_SIDECAR_URL`
  suffix the guard originally grepped for, and was silently unguarded until
  `test/deploy_hygiene_test.rb`'s pattern was widened to `/_SIDECAR_URL\z|\AADDON_SOURCE_URL\z/`
  — **any future accessory URL needs the same manual addition**, because the guard covers a
  naming convention, not a category. Consequence for OVH today: a **tools gallery with no add-ons**
  (only the built-in calculator and Material estimate),
  degrading through `Registry`'s rescue rather than 500ing, until OVH gets its own addons
  accessory.
- **The addon system test is hermetic by fixture, deliberately.**
  `test/system/addon_bundle_test.rb` reads `test/fixtures/addons/`, never the real bundle —
  pointing it at the `tinkerex-addons` repo's working copy (the dev-default assumption: checked
  out as a sibling) would make CI depend on a repo a fresh clone never has. The fixture's entry
  module imports from a **pinned bare specifier** (`fixture-dep`, declared in its own manifest's
  `pins`) and renders that module's exported value into the DOM, so a pass proves the
  **merged importmap** actually resolved a bare specifier through the proxy — not merely that
  the entry module itself loaded. Mutation-checked: blanking `pins` in the fixture manifest
  turns it red.
- **The service proxy ALLOWLISTS content types, and `image/svg+xml` is deliberately NOT on it**
  — the entry most likely to be "restored", because SVG is the box generator's main output.
  the proxy used to echo the sidecar's `Content-Type` verbatim `inline`, a same-origin
  script-execution channel: the path is routed for GET and POST while boxes' `/generate` is
  POST-only, so a plain GET returns **Werkzeug's 405 page as `text/html`** under our origin.
  SVG is script-capable and `nosniff` does not help it. Excluding it costs the generator
  **nothing** — `preview.js` reads the render with `fetch()` + `res.text()` and re-encodes it as
  a `data:` URL, and neither header affects a `fetch()` body. Two entries are load-bearing the
  other way and must stay INLINE: **`image/jpeg`** (`gallery.js` points an `<img src>` straight
  at this proxy for sample photos) and **`application/json`** (`preview.js` branches on a JSON
  content-type to read a sidecar's error message). Unlisted types degrade to
  `octet-stream` + `attachment` rather than 415, so a sidecar upgrade can't become an outage. If
  a future bundle needs an SVG in an `<img src>`, add it back **with a
  `Content-Security-Policy: sandbox` response header**, not by relaxing the list.
- **An addon save validates its filenames AT THE DOOR, backend-neutrally** —
  `Maker::MoveNode.valid_leaf_name?` in `parse_files`, not inside any adapter. Share and S3 each
  refuse a traversing name in their own `leaf!`; **chunk has no name check anywhere** (
  the sync server's commit validates the manifest exhaustively and the name not at all, and `Node`
  validates `name` for **presence only**), so `"../../escape.txt"` created a live node on the
  main deployment, bound for the changelog and every device mount. A guard that exists on two
  backends and silently does not on the third is this repo's recorded failure shape — the fix is
  the door, never a third copy in the chunk adapter. **The same door asks a SECOND question beside
  it, `Library::ReservedNames.reserved?`** (§14b): the reserved-namespace half diverged identically,
  and unlike the traversal half one arm of it was never silent — it reached this controller's
  `rescue_from FileLayer::NotFound` on share/s3, which is the bullet at the end of this section.
  The save also pre-checks destination names
  (a CHECK, not a lock) so chunk stops creating two same-named siblings in one directory, and
  `AddonDoor` (the concern every addon door includes) maps `UnsupportedOperation`/`FetchError`/
  `NotFound` **once** via `rescue_from` — as JSON with a real status, NOT a redirect-with-flash, because the only caller
  is a `fetch()` that branches on `res.ok` and **fetch follows a 302**, so answering an error the
  way success is answered reports "Saved." over a save that never happened.
- **THE CTX BLOB IS AN ADDITION; THE NINE LEGACY DATA ATTRIBUTES STAY FOR THE LIFE OF
  `api_version: "1"`.** Publishing a bundle *is* the deploy and Rails is never rebuilt, so bundles
  written against **both** shapes are live against one host at the same time — the host may never
  assume they moved with it. Guarded by reading both representations out of **ONE** rendered
  response and comparing them to each other, not by recomputing an expectation each could drift
  away from independently; mutation-checked by deleting an attribute.
- **`@maker/addon-sdk` IS A HOST PIN, AND ITS SPECIFIER IS PUBLIC API.** `merged_importmap` draws
  every host pin before the addon's own, which is what lets a bundle import it having declared
  nothing in its manifest. The FILE behind the pin may move freely; the **SPECIFIER may not change
  while `api_version: "1"` lives** — every published bundle names it, and **Rails is never rebuilt
  when a bundle is**, so nothing in this repo would notice: the failure is an addon 404ing in a
  browser against a deployment whose suite is green.
- **`initHost(ctx)` RUNS BEFORE THE BUNDLE IS IMPORTED, AND THE ORDER IS THE CONTRACT** — a
  bundle's top-level code executes at import time, so `host` must already be bound by then. The
  corollary is the part that bit twice, and it is **silent rather than loud**: an ES module is
  evaluated **ONCE PER URL PER PAGE**, so on a Turbo re-mount `initHost` builds a NEW `Host` while
  the cached module's top level does **not** re-run — a reference captured at top level
  (`const { files } = host`) then goes on serving the PREVIOUS, torn-down host's context and CSRF
  token, with nothing thrown and nothing logged. **Read through `host` at call time; never capture
  it.**
- **A WORKING TOOL IS KEPT ALIVE FOR 15 MINUTES AFTER ITS PAGE IS LEFT, AND A BUNDLE IS NEVER TOLD**
  (2026-11-24; `lib/kept_tools.js`, `addon_controller.js`, `keep_controller.js` for the Material
  estimate; spec `2026-11-24-back-button-and-kept-tools-design.md`). `disconnect()` detaches the
  LIVE mount and suspends its host instead of ending it; `connect()` asks for a kept session before
  it initializes anything and puts the same elements back. Nothing is serialised, so nothing needs
  a bundle's cooperation, and the memory is the document's: a Turbo visit keeps it, a reload does
  not. Eight things not to undo.
  1. **One session per tool, never two live mounts of one bundle.** A bundle is evaluated once per
     page and its module-level state is shared by every mount, so `take` ENDS a kept session it does
     not hand back (a link naming another saved item, file or folder). The tool is the page's PATH;
     the plain URL resumes whatever the tool was last doing.
  2. **A suspended host stays BOUND** (`suspendHost`), so a debounced render or a request in flight
     when the page was left finishes against its own host instead of throwing `host_not_initialized`
     from a timer. `initHost`/`resumeHost` move the binding without tearing a suspended host down;
     only `endHost(instance)` ends one, by instance, because by then another tool's host may be the
     bound one. `teardownHost` is kept for callers and is `unbind`.
  3. **A host comes back with the context it was served.** Nothing is refreshed on resume: the CSRF
     token is the same session's and the choosers are closures that still work. A half-refreshed
     host is neither the tool as it was nor a fresh one. The cost is stated in the spec: a kept
     tool's folder list is as old as its session.
  4. **Never across accounts.** The tab outlives a sign-out, so a session records
     `ShellHelper#kept_tool_owner` and a mismatch ends it; the two Sign out forms carry
     `data-kept-tools="discard"`, which ends them all on submit.
  5. **The clock is asked on the way back, not only by the timer** — a sleeping laptop delays
     timers — and each leaving starts the 15 minutes again. At most five sessions.
  6. **A dead copy stays where the live subtree was.** Turbo clones the page for its cache as it is
     replaced, before or after `disconnect()` runs, and a snapshot with no mount target would break
     the next `connect()`; for the Material estimate the copy is what Back shows once the session
     has expired.
  7. **A page that keeps a tool takes no Turbo preview** (`tools/_resumed`, which also draws
     "Picked up where you left off. Start over"): the preview is an inert copy holding an earlier
     visit's values, and it flashed them before a fresh mount. `previewing()` guards both
     controllers as well. `Host::LEVEL` did not move and no capability changed: a kept tool keeps
     RUNNING (OpenSCAD's viewer loop included), and a `suspend` event for bundles is not built.
  8. **The two "Search everything" forms are Turbo visits.** The box is on every page, a tool's
     included, and with `turbo: false` a search from there loaded a new document, which is the one
     thing that ends every kept tool at once. The forms that still load a page (upload, New folder,
     rename or move, pin, rescan, attach) are acts, not the look-something-up a maker leaves a
     tool for; turning one of the Turbo forms back is what the search test catches.
  `kept_tools_test.rb` (every return is a Turbo visit: Capybara's `visit` empties the memory and
  proves nothing) and `box_save_folder_test.rb` for the real bundle.
- **THE CAPABILITY MAP IS SERVER-SIDE AND HAS ONE DEFINITION** (`Maker::Addons::Host`) — §14d's
  third extension→role table is what a second copy becomes. **Every value must be a real boolean**:
  a missing key reads as `undefined` in JS and a nil reads as `false`, and neither is
  distinguishable from a deliberate "off". A capability is **NAMED BEFORE IT IS BUILT, ANSWERED
  `false`** — that is the whole compatibility mechanism, and what lets an addon be authored against
  a host level it has not met.
- **BUMP `Host::LEVEL` IN THE SAME COMMIT THAT FLIPS A CAPABILITY TO TRUE.** A manifest's
  `min_host` is the only way an addon can say "I need this", and `api_version` **equality** cannot
  express it — flip without bumping and an addon requiring the new capability has no way to name
  the host that has it.
- **A 409 `would_replace` IS A QUESTION; A 422 `name_taken` IS NOT** — the SDK throws
  `WouldReplaceError` and `NameTakenError` as distinct classes for exactly this, the same
  distinction §14f draws server-side. Collapse them and a bundle offers an Overwrite button for a
  save that can never succeed on retry.
- **THE SHIPPED SAVE PATH IS THE SDK'S, AND ITS THREE 409 ANSWERS ARE PROVED BY
  `test/system/addon_sdk_test.rb` ALONE.** Accepting, DECLINING and passing no callback at all are
  three different outcomes — re-POST with `overwrite=1`, `{cancelled: true}`, throw
  `WouldReplaceError` — so the `sdk-fixture` takes its `onReplace` answer from a `decline=` query
  param, the way it already takes `parent` and `fname`, and a Ruby test drives each.
  `test/fixtures/addons/fixture/save.js` LOOKS LIKE THE SAME PROOF AND IS NOT: it is a raw-ctx
  duplicate of the helper the real bundles dropped when the SDK absorbed this dance, and it has
  already drifted (it reads only the FLAT `{error: "would_replace"}` body, where `errorFrom` reads
  the nested shape too). It stays because `fixture` deliberately holds the raw-ctx path so both
  halves of the compatibility rule are covered by something that runs (`manifests.json`'s
  `sdk-fixture` entry) — never as evidence about shipped code. **Neither file is the other's
  guard:** a decline asserted through save.js left the SDK's own decline branch with zero assertions
  anywhere, for the life of the SDK, while reading as covered.
- **A SAVE CARRYING `state_id` REVISES, AND THE OWN-FILE EXEMPTION COVERS BOTH COLLISION CHECKS, NOT
  ONE.** `Tools::AddonsController#create` resolves the target through `#addon_states` (404 if it does
  not, never a silent fallback to creating — that would file a revision of an existing design as an
  unrelated one, the pile-up the feature exists to end), and a collision with one of THAT item's own
  `AddonFile` nodes is an approved replace while every other collision keeps today's answer. Both
  halves are needed and they fail in OPPOSITE directions, which is why `owned` is a **required**
  parameter on each rather than a defaulted one: `refuse_taken_names!` (picked folder, terminal 422)
  is the only check a box in a plain library folder ever reaches, so exempting only
  `resolve_placements` leaves the mainline re-save the dead end this arc exists to close; exempting
  only `refuse_taken_names!` lets the write land as a **CREATE** — probed on chunk, a second live
  node with the same name in one directory, and on share/s3 the port's own clobber refusal turns the
  exemption straight back into the 422. An **absent OR empty** `state_id` creates, byte-identical to
  before: `present?`, never `!nil?`, because a bundle rendering an empty hidden field is the natural
  way to say "no target yet" and the whole suite stayed green over the `!nil?` spelling.
- **THAT EXEMPTION IS BY NODE IDENTITY, NOT BY `(parent, name)` — `except_node_id:`, the parameter
  `Maker::MoveNode.collision?` has always had for this and was being passed nil.** Skipping the query
  instead ("this state owns that (parent, name), so wave it through") is a DIFFERENT rule, and the
  difference is a live defect on chunk: two live siblings sharing one `(parent, name)` are reachable
  there, since the sync server validates a manifest exhaustively and the name not at all (§14a), so a
  device push can land one. With the check skipped that save answered **302, rewrote the node this
  state does NOT own, and ADOPTED it into `state.files`** — §14a's orphaning shape with the sign
  flipped, introduced by the very commit that added the exemption. `resolve_placements`' cheaper
  `.key?` arm is safe only because it runs AFTER this one; reorder the two and it stops being.
- **A REVISING BUNDLE MUST GO ON EDITING THE BOX ITS OWN CREATE MADE, AND THE SAVE DOOR DOES NOT
  SAY WHICH ONE.** The exemption above covers only a save that NAMES its box, so an editor that still
  believes it is making a new box sends its second save as another create, and in a plain folder
  that is `#refuse_taken_names!`'s terminal 422, refused by the file the first save just wrote. That
  shipped in the Box Generator: save, tweak, save again was a dead end (2026-11-05). `#create`
  answers success with a redirect, so `host.files.save`'s `data` is `{}` and carries no id; the
  boxes editor reads it from the states list refreshed after the save (`findCreated`: the one new
  entry with this generator and this name, else nothing adopted). **A project folder MASKS the
  gap:** the intake nudge vacates the picked folder, so the same save meets the answerable 409 and
  a join offer instead. That is why `box_revisions_test.rb` drives save-tweak-save into the library
  root as well as into a project folder. A JSON success branch on `#create` would remove the
  lookup, needs a `Host::LEVEL` bump, and still leaves the fallback in the bundle, because bundles
  and Rails deploy separately.
- **A REVISION ROW IS IMMUTABLE, AND `attr_readonly` IS WHAT REFUSES THE REWRITE — NOT THE MISSING
  `updated_at`.** `Maker::AddonStateRevision` marks `addon_state_id`/`revision`/`data` readonly, so
  assignment, `update!` AND `update_columns` all raise on a persisted row (the last with the parent
  class `ActiveRecordError`, not `ReadonlyAttributeError` — a `rescue` written for one will not catch
  the other). `update_all` and raw SQL bypass it entirely, the §14e refcount blind spot again; the
  migration's own backfill is the one legitimate writer that goes around it. **`created_at` is
  deliberately OUTSIDE the list**, so "immutable" means the snapshot — identity, number, params.
  There being no `updated_at` column stops nothing by itself; what it buys is that a rewrite forced
  through one of those doors has no timestamp to bump, so it cannot look like a sanctioned save.
- **`maker_addon_states.revision` IS THE CURRENT NUMBER AND THERE IS NO COUNT COLUMN**, because
  nothing deletes a revision, so the count equals the number. Add one with the deletion, not before —
  today it would be a second value to keep in step for no present reader.
- **`maker_addon_files.revision` IS NOT A COUNT EITHER: IT IS THE SAVE THAT LAST WROTE THAT ROW**,
  stamped by `LibraryOutput#upsert_file!` on the update as much as the create. The rows earlier
  saves left stay (the save door deletes no user bytes), and `AddonState#files` and
  `#latest_output_folder` both order `revision DESC, position, id`, so `files[0]` in the states list and
  where a reopen starts PREFER the latest save's output. Prefer, not guarantee: rows written before
  the column existed were all backfilled to their state's number at the deploy, so they tie and keep
  the old `(position, id)` order, which can put a stale one first; and a reopen skips a trashed
  output for the newest LIVE one, which may be an earlier save's.
- **`Host::LEVEL` 3 IS THE WHOLE FEATURE DETECT FOR REVISING, AND IT IS THE FIRST BUMP THAT FLIPPED
  NO CAPABILITY.** No name was added, for the same reason binary output has none at level 2: revising
  is the SAME `library:write` door growing an optional parameter, so a capability would answer `true`
  for exactly the hosts that answer `library:write` true and would carry no information. `min_host: 3`
  is how a bundle requires it. **`state:crud` stays reserved and false** and keeps its own meaning —
  the direct `PATCH`/`DELETE /tools/:key/states/:id` endpoints, which this is not; `host.state
  .revisions` therefore gates on **`state:list`**, the read side it actually belongs to, or it would
  throw on every host there is. The level is pinned in **two** places on purpose (`host_test.rb`'s
  ledger and the rendered-ctx literal); both moved at level 4 (the second bump that flipped nothing,
  the `fileName` bullet below) and both must move again at the next.
- **`GET /tools/:key/states` STAYS ONE ENTRY PER SAVED ITEM FOR THE LIFE OF `api_version: "1"`, AND
  `revision` IS AN ADDITIVE KEY ON IT — never a `revisions` array.** That is exactly what let every
  already-published bundle keep working across this change (§14c: publishing a bundle IS the deploy,
  Rails is never rebuilt), and a revision appearing as a second entry would turn one design back into
  the growing pile the feature ends. The history is served lazily by `Tools::AddonStateRevisionsController`, **unbounded on
  purpose**: a cap without paging is §14b's silent truncation, and a bundle handed a history that
  quietly stops at N cannot tell that from a design saved N times. If human save frequency ever stops
  bounding it, the fix is **paging**, not a bare limit.
- **`?state=` IS A HINT AND ANSWERS nil; THE SAME ID AT `#create`/THE REVISIONS DOOR IS A 404. DO NOT
  HARMONISE THEM.** An unknown, foreign or other-addon id must never 404 the tool — a stale bookmark
  or a deleted box would take the page down — while a save or a history read naming one is a bundle
  bug that must not silently do something else. `AddonDoor#find_addon_state` decides nothing itself for
  exactly that reason. The SDK's `host.launch` getter answers `{stateId: null, fileId: null,
  fileName: null, ...ctx.launch}` so a bundle on a LEVEL-2 host (which sends no `launch` key at all)
  still reads an object rather than `undefined` — which means dropping `stateId` from inside the
  server's hash would NOT surface as a missing value. **Keep the key in `addon_ctx`.**
- **WHERE A SAVE STARTS IS `Tools::AddonsController#tool_destination_node_id`: FOUR STEPS, FIRST
  ANSWER WINS, AND NEVER SESSION OR USER STATE.** (1) `?in=` naming a live folder of the user's —
  New ▸ <tool> sets it to the folder the menu was opened from; (2) `?state=` naming one of this
  tool's saved states — the folder THAT state's output lives in now, preferring its latest save's
  (the `maker_addon_files.revision` bullet above), so a reopen link (they all carry `state=`
  already) starts a revision where its file is, and `#resolve_placements`' owned arm replaces it in
  place there; (3) the folder of the tool's most recent LIVE output, **mapped up to
  its owning project's folder** when it sits inside one; (4) nil, the library root. The bundle's own
  "Save into" field shows this and changes it; the host decides only where that field begins, and
  there is no host destination bar (structural redesign spec §7, as slice 4 amended it). It replaced
  the global current project, whose names `test/architecture_invariants_test.rb` now forbids.
  **Step 3's mapping is not cosmetic: it decides which refusal a same-name save meets.** The eager
  intake nudge files `Projects/<slug>/x.svg` into `design/` (§14f), so the raw last-output folder
  is the CATEGORY folder, and a same-name save there is `#refuse_taken_names!`'s terminal 422
  `name_taken`. Mapped up to the project root, the same save reaches `#resolve_placements`' 409
  `would_replace` — the "save as revision 2" offer, a question rather than a dead end (the 409/422
  rule above). `test/system/box_revisions_test.rb`'s join test reaches that offer only through step
  3, which makes it the mapping's mutation check. Two spellings not to tidy: the "no output" test is
  `rows.empty?`, **never `any?`**, because `[nil]` is the answer "the newest output sits at the
  library root" and `[nil].any?` is false, which silently turns the root into a fall-through to an
  older output's folder; and the folder is a **LEFT** join, so an output at the root is still a row
  while a trashed folder disqualifies its output rather than answering a tombstone's id. Step 3 is
  one statement and the mapping walks the request's own `Maker::LibraryTree`, so
  `page_query_budget_test.rb` pins the page's query count constant in the number of saved states.
- **`?in=` IS A HINT EXACTLY AS `?state=` IS: A STRING ONLY, VALIDATED AS A LIVE FOLDER OF THIS
  USER'S, AND ANY MISS FALLS THROUGH TO THE NEXT STEP — NEVER AN ERROR.** A stale bookmark, a
  trashed folder, a file's id and another user's folder all fall through to step 2, because a link
  that outlived its folder must not take the tool down. The `is_a?(String)` check is load-bearing for
  `#find_addon_state`'s reason: `?in[]=a&in[]=b` arrives as an Array, and `find_by(node_id: [...])`
  is an IN lookup answering whichever row the planner meets first. `Tools::NewMenusController#show`
  echoes its own `in=` into each tool link WITHOUT validating it, because the tool page does, so a
  bad value costs only a link to the tool's own default. There is no stricter door to harmonise it
  with: the save never reads `?in=`, since the bundle's field sends its choice as `folderNodeId`, and
  `Tools::LibraryFolders#chosen_parent_node_id` resolves that on its own.
- **`?file=` IS A HINT EXACTLY AS `?in=` AND `?state=` ARE: A STRING ONLY, VALIDATED AS A LIVE FILE
  OF THIS USER'S, AND ANY MISS ANSWERS nil — NEVER AN ERROR** (host level 4,
  `Tools::AddonsController#launch_file`). A folder's id, a tombstone, a stranger's file and an
  unknown id each render the tool with `launch.fileId` null, because a link that outlived its file
  must not take the tool down; the bundle reads the bytes through `host.files.read`, whose own 404
  answers for a file that went between the page and the read. The `is_a?(String)` check is
  load-bearing for `#find_addon_state`'s reason: `?file[]=a&file[]=b` is an IN lookup that RESOLVES,
  to a file nobody named, which the bundle would then read and name its output after. It is also
  step 2 of where a save starts (`#tool_destination_node_id`): the file's folder, mapped up to its
  owning project's folder for step 4's reason, and the ROOT is one of its answers — a file at the
  root starts its tool at the root, as `?state=`'s `[nil]` does — which is why the step lives inside
  `#destination_from_file_or_outputs` and not as a third `||` operand. The folder must be a live dir
  of the request's own `Maker::LibraryTree`, or `owning_project_folder`'s nil for a broken chain
  would start the tool inside the tombstone. `Tools::OpenWithMenusController#show` reads the same hint
  the same way (a String, a live file, `kind: "file"`) and renders its frame empty for every miss.
- **THE OPEN-WITH FRAME IS LAZY, AND THE RIGHT-CLICK FILE MENU DELIBERATELY HAS NO ENTRY FOR IT.**
  `files/show.html.erb` points a `loading="lazy"` turbo-frame at `GET /tools/open_with?file=`, and
  the file page's own render never touches the addon registry — `addon_origin_surfaces_test.rb` pins
  that at zero manifest fetches for a file no addon made. Listing tools means reading the registry,
  a manifest fetch over HTTP behind a 5-minute cache, and that is exactly why `Maker::AddonOrigin`
  consults it only when a node query found a hit: on an addon-source outage an unconditional read is
  a slow Files page for a maker who has never opened `/tools`. The file menu is built per row on the
  Files index, so an entry there would be that read on EVERY Files render; the file page already
  pays one when the file has an origin, and the frame pays it once, on demand, in a request of its
  own. Two things not to undo: the route is TWO segments and sits ABOVE `tools/:key` (the routes
  comment's standing rule; move it and the frame fills with a 404 — `home_controller_test.rb`'s
  open_with tests are the mutation check), and the frame carries `target="_top"`, because a link
  inside a frame navigates the frame and the tool page has no frame to answer with.
- **`fileName` TRAVELS IN `launch` BECAUSE `files.read` ANSWERS BYTES WITH NO NAME.** A bundle
  needs the name to tell `.stl` from `.obj` and to name what it writes back, and the only other way
  to it is an endpoint that does not exist — a node's name by id — plus a URL shape the SDK exists
  to hide. All three keys are ALWAYS present in `addon_ctx[:launch]`, null when empty, for
  `stateId`'s reason: the SDK's getter answers `{stateId: null, fileId: null, fileName: null,
  ...ctx.launch}`, so dropping one from the server's hash would NOT surface as a missing value —
  the getter would quietly supply the null, and `addon_sdk_test.rb`'s Open-with journey is what goes
  red. `Host::LEVEL` 4 flipped no capability, for level 3's reason (the existing `library:read` door
  pointed at a file by the host), and spec §2 says a tool must NOT require it: a level-3 host ignores
  `opens`, reads both as null, and the tool still works through its own picker, which is what lets
  the host and the bundles deploy in either order.
- **THE FILE→STATE REVERSE LOOKUP CONSULTS THE REGISTRY ONLY WHEN THE NODE QUERY FOUND A HIT.**
  `Maker::AddonOrigin.for` makes no `Registry` call at all and `AddonOrigins#addon_origins_for` returns
  early when it is empty, so a library with no addon output never touches the addon source — a
  manifest fetch over HTTP behind a 5-minute cache. Collapse the two steps and an addon-source outage
  becomes a slow Files page for a user who has never opened `/tools`. Pinned with a **counting**
  double, not a raising one: `Registry.manifests` rescues `StandardError` and answers `[]`, so a
  raising stub is swallowed and the regression passes.
- **DO NOT COLLAPSE `Maker::AddonOrigin.for`'S TWO STATEMENTS INTO A JOIN.** The join never reaches
  the `node_id` index, so its cost grows with the user's SAVED-STATE COUNT — including on the
  all-miss path, which is the ordinary library that has never saved anything from an addon — and no
  query-count test can see it, because it is all inside one statement. Measurements are in the
  method's own comment and in `docs/STATUS.md`.
- **THE SDK REFUSES A NON-STRING/NON-INTEGER `stateId` RATHER THAN COERCING IT.** `String(...)` would
  launder the value straight past the server's own allowlist: `String([1, 2])` is `"1,2"`, a perfectly
  good String to `#find_addon_state`, and ActiveRecord's integer cast resolves `find_by(id: "15,16")`
  to state **15** — probed against real rows. So a save would have renamed a different design, bumped
  its revision and attached a file to it, silently, on the door that WRITES. It is deliberately not a
  validation of the string itself (`"1abc"` casts to 1 and opens state 1 — a bound parameter inside
  both the user and addon scopes, with nothing to reach); what is refused is only the shape JS itself
  would flatten.
- **`defaultFolder` NAMES TWO DIFFERENT SHAPES, DELIBERATELY.** The raw `ctx.defaultFolder` handed
  to `mount` is a **STRING node id**; the server's ctx blob carries `defaultFolder: {nodeId,
  label}`. Harmless only because the SDK never exposes its copy — so **never add a
  `host.defaultFolder` accessor**, which would silently hand an object to every bundle that expects
  a string.
- **`defaultFolder`'S VALUE CHANGED IN SLICE 4 AND ITS TWO SHAPES DID NOT, WHICH IS WHY NO BUNDLE
  HAD TO MOVE.** It used to carry the current project's folder. It now carries
  `#tool_destination_node_id`'s answer. The raw string, the blob's `{nodeId, label}` and
  `defaultFolderLabel` are filled exactly as before. The cross-repo check (structural redesign spec
  §9.1, against `chaim354/tinkerex-addons` @ `b0e6c0f`) found that the bundles read nothing else of
  the host's: no `.current-project select`, no `current_project`, no `project_id`, no host DOM. That
  is the whole reason a change to where every save starts shipped with a README correction in that
  repo and no bundle release. **Keep that discipline for any later change to the default**: change
  what fills the keys, never their names or shapes, for the life of `api_version: "1"`. Otherwise it
  becomes the coordinated two-repo move the check existed to rule out.
- **AN EDGE PARAM'S OPTION READS `"{letter} — {description}"` AND CARRIES THE BARE LETTER AS ITS
  VALUE.** boxes.py's edge choices are single letters — `top_edge` offers sixteen — and a letter on
  its own is not a choice anyone can make; upstream's own web UI never showed them bare
  (`ArgparseEdgeType` carries `names = edges.getDescriptions()` and composes each option from it).
  `sidecar/boxes/app.py`'s `_choice_labels` advertises that map per param as **`choice_labels`** and
  `fields.js` composes the text. **Three things not to undo.** The label is **DISPLAY ONLY**:
  boxes.py parses the letter and `paramValues` reads `el.value`, so a label written into the VALUE
  looks right on screen and 422s every render. **`choices` stays the authority on the set and its
  ORDER**; the map only explains it. And **an absent map must fall through to the bare value** — it
  is absent for every ordinary enum (`FingerJoint_style`, `Lid_style`) and for any sidecar older
  than the key, so a bundle that assumes it renders `"rectangular — undefined"` right across a
  mid-rollout deployment. Keyed on the argparse TYPE carrying a `names` map, **never on a list of
  param names**: ten dests are edge-typed in the pinned boxes.py, not the two a user meets first.
- **A SIDECAR'S ERROR NEVER RUNS THROUGH THE HOST'S ERROR TABLE.** A sidecar answers **prose** in
  its `error` key, not a code, so `errorFrom` would put the message in `.code` and generic filler
  in `.message` — and a non-JSON body (Werkzeug's HTML 405, the proxy's own body-less 404) would be
  consumed by the failing `res.json()` and lost entirely. `service.*` raises `ServiceError`, built
  from the status and the raw text.
- **A GARBAGE OPENSCAD PARAMETER VALUE RENDERS SUCCESSFULLY, WITH THE DEFAULT GEOMETRY — SO THE
  SIDECAR REFUSES IT, AND THERE IS EXACTLY ONE COPY OF THAT CHECK.** Observed, not reasoned:
  `{"cols": "))("}` comes back **200** because OpenSCAD's `parameterSet` silently *ignores* a value
  it cannot parse, so a pass-through turns a typo into a default-sized model saved to the library
  with no feedback anywhere. `sidecar/openscad/coerce.py` checks every submitted value against the
  schema `schema.py` derived for that same source and **refuses** what will not coerce. It lived in
  Rails (`app/services/openscad_params.rb`) until 2026-08-12 and was **deleted, not duplicated**, on
  the way out — a browser bundle cannot call a Rails service object, and a guard that runs on one
  caller's path and silently does not on another's is this repo's recorded failure shape. Four
  things travel with it: **`choices` beats `type`** (schema.py's TRAP 3 — an enum's declared type is
  the type of its *values*); the bool mapping is an **ALLOWLIST**, never a framework boolean cast,
  which maps everything outside its false-list to **`true`** — garbage silently becoming `true` is
  the same bug wearing a hat; **min/max are NOT enforced**, deliberately, because OpenSCAD *honours*
  an out-of-range number rather than ignoring it, so refusing one adds false rejections and prevents
  nothing; and messages are **truncated** so a pasted value cannot become the message.
- **THE SIDECAR ANSWERS 422 FOR TWO DIFFERENT THINGS, AND ONLY `code: "invalid_params"` TELLS THEM
  APART — AND THE CONSUMER OF THAT DISTINCTION IS NOW A BUNDLE, NOT RAILS.** A `.scad` it cannot
  parse and a *value* it refuses are both client conditions and both 422, but they want different
  UI: a rejected value must come back as a form error with the user's own entries still in it, a
  broken source has to send the user back to the catalog. That branch used to be Rails' —
  `OpenscadClient::InvalidParams`, a subclass of `Error`, with `#create`'s two rescue arms ordered
  subclass-first — and **all of it went with `Tools::OpenscadController` on 2026-08-12**. The rule
  that survives is the one about the WIRE: **branch on the `code`, never on the prose**, because
  the prose is a human sentence a sidecar release can reword without anything downstream being
  rebuilt — which is now doubly true, since the downstream is a bundle published from another repo.
  Note the SDK does not do this branching for you: `service.*` raises `ServiceError` built from the
  status and the RAW TEXT, deliberately (see the sidecar-error bullet above), so a bundle that needs
  the distinction reads `code` out of the body itself.
- **THE SDK REJECTS A `.`, `..` OR EMPTY PATH SEGMENT RATHER THAN ENCODING IT** —
  `encodeURIComponent("..")` is `".."`, so the **browser** normalizes the path before the request
  is sent and it never reaches the route the server guards: it misroutes **silently** instead of
  being refused. Same rule as §14a's `key_for` and `validate_asset_path!` above: **reject, never
  normalize.** **THE SERVICE NAME IS THE SAME URL AND GETS THE SAME REFUSAL** — it went unguarded
  while the `path` beside it did, which made the invariant true of only part of one URL. It
  additionally rejects a `/` **outright rather than splitting it into segments**, because `:service`
  is one Rails segment matched VERBATIM against the manifest's `services` list, so `"a/b"` cannot
  name a service on any host; splitting would normalize a structural error, and would leave the
  contract incoherent (`"../.."` refused, `"a/b"` accepted) for a value that is one segment by
  definition. Only `.`, `..` and `""` survive `encodeURIComponent` — `\`, `#`, `?`, `%` need no
  clause. Proven in a **browser** (`addon_sdk_test.rb`), because the normalization is the URL
  parser's and no server-side test can observe it.
- **`service.post` SENDS A JSON BODY, AND A `FormData` IS NOT AN EQUIVALENT SPELLING OF IT.**
  multipart/form-data serialization **normalizes every text entry's newlines to CRLF** (the HTML
  standard's own encoding algorithm), and it happens INSIDE THE BROWSER, *after* `append` returns —
  so a `<textarea>` whose DOM value is LF-clean reached the sidecar as `"+-+-+-+\r\n…"` with no
  bundle-side fix possible and nothing anywhere reporting it. boxes.py's TrayLayout, whose entire
  input is that ASCII art, then rendered the wrong tray. `append` ALSO stringifies a nested value to
  the literal `"[object Object]"`, and `{generator, params: {…}}` is the shape of every real sidecar
  call. **The server end always wanted JSON** — `ServiceProxy#call` re-emits `params` as a JSON body
  because Flask's `request.get_json(force=True)` cannot read a form body — so the whole corruption
  was one-sided and the fix is one-sided. **A unit assertion cannot see this**: every layer this repo
  can call directly holds a clean string. Pinned in a real browser by `addon_sdk_test.rb`, asserting
  on **what the proxy RECEIVED** (`FakeServiceProxy#calls`), never on the SDK's intent.
- **`wrap_parameters format: []` IN `AddonDoor` IS LOAD-BEARING FOR THE SERVICE PROXY.** Rails
  8 defaults `wrap_parameters format: [:json]` in the FRAMEWORK — there is no initializer in this
  repo, so grepping `config/` finds nothing and the behaviour reads as absent. It is not:
  ParamsWrapper **merges a complete duplicate of the body** under a controller-derived key into
  `request.request_parameters`, which is verbatim what `Tools::AddonServicesController` forwards to the sidecar. Probed: a
  `{generator, params}` body arrived as `{…, "addon" => {…the whole body again…}}`. Inert while the
  transport was multipart, live the moment it became JSON — a doubled request body on every
  debounced render, which boxes.py tolerates, which is exactly why nothing would have reported it.
- **`service.url` SHARES ONE URL BUILDER WITH `get`/`post`, WHICH IS THE WHOLE SAFETY ARGUMENT.** It
  hands a raw string to an attribute the **browser** dereferences, so there is no request for a
  server guard to inspect afterwards — a builder that skipped `encodeServiceName` /
  `encodePathSegments` would be the bullet above's traversal hole with a friendly name. Hence
  `_serviceUrl`, shared by all three, rather than three call sites that must agree. It exists
  because `get` PERFORMS the request and resolves a `Response`, which cannot feed an `<img src>`;
  fetch-and-objectURL defeats `loading="lazy"` across a tile grid and leaks a blob per card. The
  proxy's `image/jpeg` allowlist entry (above) is for exactly this call site.
- **AN ABORT IS RETHROWN VERBATIM AND MUST NEVER BECOME `ServiceUnavailableError`** — that class
  means "retry later, there is nothing to fix now", which is a lie about a request the bundle
  cancelled itself, and would make a superseded render paint an error banner. **The condition is
  `init.signal?.aborted`, NOT `err.name === "AbortError"`**: `abort(reason)` makes fetch reject with
  THAT reason (a plain `Error`, name `"Error"`), so the name test works for the simple caller and
  **silently fails for the careful one**. Mutation-checked in both directions.
- **A `service_timeouts` VALUE ABOVE `ADDON_SERVICE_MAX_TIMEOUT` GETS THE CAP, NOT AN ERROR** —
  the manifest is remote and versioned independently of this host, so refusing would take a working
  addon down on a deploy that merely lowered the ceiling. The cap is applied at the point of use
  (`ServiceProxy.read_timeout_for`), **not** in `Registry`, so lowering it does not wait out the
  5-minute manifest cache; `Registry` records what was ASKED FOR and filters to **positive Integers
  per entry** (a `"90"` string coerced would honour what a JSON manifest should not contain; a `0`
  is read by Net::HTTP as "give up immediately", so honouring it takes the sidecar down rather than
  degrading). **The ceiling exists because the proxy is SYNCHRONOUS**: the service proxy holds a Puma
  thread for the whole round trip and production runs `RAILS_MAX_THREADS: 16` on one worker, so 16
  concurrent renders at the cap occupy every thread for two minutes and queue the addon page itself
  behind them. Raising it raises worst-case head-of-line blocking; the fix for a genuinely long
  render is an async job, which spec §13 lists as **not reserved** — no capability name, nothing to
  feature-detect — so a bigger number here is not a substitute for building one.
- **A `states_key` POINTING AT ANOTHER ADDON REQUIRES A MUTUAL DECLARATION** — the claimant names
  the target, the target names the claimant back in `shares_states_with`, **and the target must
  itself be a VALID addon** (`build` must succeed on it), or an entry `build` rejects confers a
  grant nobody can audit. Anything else is SKIPPED, **including a claim on an addon absent from the
  index** (the permissive "no target, no harm" reading lets a typo reserve a namespace and start
  colliding the day the real addon ships). Closes the 2026-08-03 audit's §2.1. The check lives in
  `Registry.all`, **not `build`**, because it is a question about a PAIR of manifests and `build` is
  handed one. The skip is reported like any other — `Registry.problems` names it in the three places
  the manifest-driven bullet above lists. **It is NOT recursive, and an earlier comment claiming
  otherwise was false:** a target skipped by this same check still confers a grant (probed — A
  admitted, B absent). Harmless, and
  the reason is the invariant: that target still wrote `shares_states_with` itself, so **consent**,
  not gallery visibility, is the property being enforced.
- **THAT REFUSAL MUST SKIP, NOT GREY OUT — AND IT IS THE OPPOSITE CHOICE FROM `min_host` ONE METHOD
  AWAY.** No action in any addon door (`AddonDoor`) gates on `available?`. Every reader of it is
  cosmetic: the gallery card (`app/views/tools/home/index.html.erb`), the addon page, which draws
  `unavailable_reason` instead of mounting the bundle (`app/views/tools/addons/show.html.erb`,
  2026-11-02), the New menu's list (`Tools::NewMenusController`) and the pin door's refusal
  (`Tools::PinsController`). So a listed-but-unavailable addon is still
  `Registry.find`-able, still resolves through `load_addon`, and still serves `@addon.states_key`
  from the states list and `#create`. Greying an unreciprocated claim out would **look closed while
  leaving the hole open**. Do not harmonise the two.
- **THE MANIFEST'S `icon` IS REQUIRED AND NEVER DRAWN (2026-11-02, UX audit G1).** It is an emoji
  by convention and the interface draws none (design-system.md rule 13), so the gallery draws a
  monogram tile from the title (`tools/home/_addon_mark`) and the addon page's h1 is the title alone.
  It stays in `Registry::REQUIRED`: every published bundle sends it, and dropping a required key is
  a contract change for a field nothing now reads. `test/no_emoji_test.rb` cannot see manifest
  data, so `tools_gallery_test.rb` renders the gallery over emoji icons and refuses any in the page.
- **`Addon#available?` IS NO LONGER HARDCODED TRUE, AND THE GALLERY SHOWS A REASON RATHER THAN A
  FIXED SENTENCE.** It was true for as long as "registered" meant "fetchable"; `min_host` gives it a
  second real answer. A too-new addon is still **BUILT** and still **LISTED** — skipping it is the
  easy wrong answer, because an addon that silently never appears reads as a broken deploy rather
  than as a version floor, and the old hardcoded "Not configured on this deployment" would send an
  operator to check env vars that are fine.
- **A NON-INTEGER `min_host` IS IGNORED, NOT COERCED.** `"2".to_i` is 2, which would honour a value
  a JSON manifest should not contain. Ignoring it leaves the addon **AVAILABLE** — the failure
  direction an operator can diagnose, rather than one that makes an addon vanish.
- **EXACTLY ONE DECLARED PERMISSION IS CHECKED — `library:read`, BY `Tools::AddonFilesController` — AND IT IS
  DECLARATION CONSISTENCY, NOT CONTAINMENT.** Every other name is displayed only. `states_key` is
  not an inter-addon boundary either: a bundle runs same-origin in the session and can call another
  addon's `/tools/<key>/states` — or another addon's `/tools/<key>/file/<id>`, whose manifest may
  well declare the permission — directly, so what the mutual declaration closes is only that a
  manifest can no longer redirect **its own saves** into another addon's namespace by declaration
  alone. Do not describe any of it as a boundary (spec §8.1 says so in those words; this repo's
  recorded failure shape is a guard everyone believed in that never worked). What the one check
  buys is that an addon which starts reading the library must SAY SO where the operator reads
  at publish time — its gallery card's Permissions dialog (the card's right-click menu, since
  2026-11-23; a footer on the card before that) and its own page — in a deployment where publishing a bundle IS the deploy. **Do not add
  enforcement for the rest without the finished vocabulary:** `data:read:<addon>/<collection>` does
  not exist until PR 4, and `service:<name>` must reconcile with today's `services` key.
- **THE PERMISSION VOCABULARY HAS ONE DEFINITION** (`Maker::Addons::Permissions`), distinct from
  `Host::CAPABILITIES` — a capability is what the host CAN do, a permission is what an addon SAYS it
  wants, and they already diverge (`state` / `project:read` here against `state:list` /
  `state:crud` / `project:current` there). **An unknown name falls back to its own raw spelling**
  rather than rendering blank: a card that silently understates what an addon asked for is worse
  than one showing a developer-facing string.
- **`rescue_from FileLayer::NotFound` IN `AddonDoor` IS REACHABLE ON SHARE/S3 ONLY,
  AND NOT FOR THE FOLDER REASON ITS COMMENT USED TO CLAIM.** A stale/foreign `parent_node_id`
  resolves to `nil` = the library ROOT in `chosen_parent_node_id` **before any port call**, so that
  save answers **302 and succeeds** (probed on all three; `docs/addon-api-v1.md` §5 carries the
  author-facing consequence). What used to reach it was an output NAME the scan can never observe —
  `observable!`, §14b's skip-list rule: `.DS_Store`, `._x`, `__MACOSX`, `.Trashes`, root `.trash`,
  and `.maker-tmp-*` **on share but not s3** (`S3#observable!` omits `TEMP_PREFIX` on purpose) —
  while **chunk accepted all of them**, because `write_chunk` never calls the port. That arm is
  **now closed one layer earlier**, by `Library::ReservedNames.reserved?` in `#parse_files` (§14b),
  which refuses those names at the door on every backend before a backend is even chosen. **So the
  arm's one remaining cause is the TOCTOU** — a destination folder tombstoned between
  `chosen_parent_node_id`'s lookup and the port write, a real window on share/s3 where
  `Library::ScanJob` tombstones a folder removed on the NAS. Its message still names the
  reserved-name cause too, deliberately wider than the arm: trimming a user-facing sentence on the
  strength of an unreachability argument is the move §14e says to probe rather than trust.
- **A FILE'S CONTENT NEVER CROSSES THE WIRE AS A BARE MULTIPART TEXT FIELD, AND THE SAVE DOOR'S TWO
  SHAPES ARE SAFE FOR TWO DIFFERENT REASONS.** multipart serialization rewrites every TEXT entry's
  newlines to CRLF inside the browser, after `append` — the §14c defect above, one door over. A
  string `body` rides inside the JSON `files` field, where JSON ESCAPING means the serializer never
  sees a newline; a binary body rides as a `parts[fN]` FILE part, which the same algorithm
  transmits verbatim precisely because it is not text. Understand BOTH before adding a third shape:
  the obvious "just append the body" is neither, and would corrupt every G-code, CSV, `.scad` and
  SVG an addon writes — silently, since the file still saves and still opens. Pinned in a real
  browser (`addon_sdk_test.rb` renders `<LF>`/`<CR>` explicitly, because Capybara normalizes
  whitespace and the corruption is invisible to an ordinary text assertion).
- **THE JSON `files` ARRAY IS THE ORDERED MANIFEST FOR BOTH SHAPES; A PART IS REFERENCED, NEVER
  LISTED SEPARATELY.** Order is load-bearing (`AddonFile#position`, and `placements[i]` pairs a file
  with the destination resolved for it), and a request carrying two collections has no ordering rule
  that is not implicit. **The NAME always comes from the JSON entry and never from the part's own
  `filename`** — one source, which is what lets `valid_leaf_name?` + `ReservedNames` cover both
  shapes with no second copy. **The CONTENT TYPE is the opposite: from the PART, never guessed from
  the name** (spec §6.1).
- **A `part` IS LOOKED UP INSIDE `parts[…]` AND MUST BE AN `UploadedFile`.** The key is
  client-supplied and indexes a params hash: at the top level `part: "name"` resolves to the state's
  own name — a String, which answers `#size` in CHARACTERS (mis-measuring the cap) and has no
  `#read` (a 500). Both halves are needed and are separately mutation-checked; the namespace alone
  is what refuses a real upload posted under some *other* top-level key.
- **`ADDON_SAVE_MAX_FILES`/`ADDON_SAVE_MAX_BYTES` DEFAULT TO 8 AND 4_000_000 AND ARE PER-REQUEST.**
  Bytes is a TOTAL across the save, not a per-file allowance — making it per-file would LOOSEN
  today's rule, and a cap that grows when it is made explicit is not the same cap. Sources are SIZED
  before any is READ, so an oversized part never enters the heap. A garbage value falls back to the
  default, never to 0: `"four".to_i` is 0 and a 0 cap refuses every save in the deployment.
  **THE TWO WIRE SHAPES HIT DIFFERENT RACK LIMITS** (verified, rack 3.2.6): a url-encoded body dies
  at `RACK_QUERY_PARSER_BYTESIZE_LIMIT` (4 MiB) as a bare 400 before the action runs, while
  multipart is bound by `RACK_MULTIPART_PARSER_BYTESIZE_LIMIT` (10 GiB) — including the JSON `files`
  field inside it, which the multipart parser handles and `each_query_pair` never sees. So a raised
  cap means something to the SDK (always multipart) and nothing to a hand-rolled url-encoded POST.
- **`GET /tools/:key/file/:node_id` IS ALWAYS `application/octet-stream` + `attachment`, WHATEVER
  THE FILE IS, AND THERE IS DELIBERATELY NO BYTE-URL HELPER.** Its only caller is
  `host.files.read`, a `fetch` reading `.arrayBuffer()`, and neither header affects a fetch body —
  so this costs nothing and removes the inline case entirely, rather than re-deriving
  `FileDelivery::SAFE_INLINE_TYPES` (the allowlist `Files::BlobsController#show` and the public file route
  share since stage 3, S3-4) for a caller that is not a browser tab.
  **Serving Marcel's type instead was a LIVE BUG, found by probing:** a `.js` in the library came
  back `text/javascript`, and `verify_same_origin_request` (an `append_after_action` firing on any
  non-XHR JavaScript response — and `fetch` sets no `X-Requested-With`) raised
  `InvalidCrossOriginRequest`, so the addon got a **422 HTML page** where its bytes belonged.
  **`skip_forgery_protection` would be the WORSE fix**, not an equivalent one: the asset door can afford
  that skip because its body is the same static bundle for every viewer, while this body is a
  USER'S OWN FILE — skipped, a third-party `<script src>` would execute it in the attacker's origin
  and read it out. Octet-stream + `nosniff` makes that structurally impossible and needs no list of
  script-capable types to keep current (§14b's skip-list blind spot). `Files::BlobsController#show` still
  serves Marcel's type and has the same latent shape; out of scope, recorded. A URL here also
  cannot back an `<img src>`, which is why `host.files.blobUrl` does not exist and must not be
  added. Delivery is consumed exactly as `FileDelivery#deliver_file` consumes it — all three
  variants, **no `else`** (§14a). This endpoint keeps its OWN copy of that `case` on purpose: it
  overrides both the type and the disposition unconditionally, which is the one thing the shared
  concern's policy must never do. On s3 the `Redirect` is cross-origin, so a bundle reading those bytes needs the bucket's
  CORS to allow this origin; streaming through Rails instead is what §15 forbids.
- **THAT ENDPOINT'S `NotFound` IS RESCUED IN THE ACTION, NOT LEFT TO THE CLASS-LEVEL ARM.** The
  class arm answers 422 "Your library refused that write." — right for the save door, a lie on a
  read. Same shape as `Files::GeometriesController#show` rescuing `RecordNotFound` locally (§14h). One 404
  for four causes (unknown id, a stranger's, a tombstone, a directory) so the endpoint cannot report
  which node ids are real.
- **THE `current_user` SCOPE ON THE FILE DOOR IS THE REAL GUARD, AND A TEST USING A REAL ADAPTER CANNOT
  SEE IT.** All three adapters re-scope inside `live_node!`, so deleting the controller's scope
  still answers 404 — from the port's `NotFound` — and the obvious test passes over a deleted guard.
  The port's contract is that the CALLER has already decided the request is legitimate, so an
  adapter may legitimately trust it. Pinned with a port double that does (`PermissiveDownloadPort`).
- **FILE-PICKER EXTENSION FILTERING IS CLIENT-SIDE, AND FOLDERS ARE NEVER FILTERED.**
  `/library/children` already answers one bounded folder, so a server-side filter buys no round
  trips and costs a second definition of the extension vocabulary on an endpoint the form-field
  chooser shares (§14d's one-vocabulary rule). Filtering folders would hide the path TO a matching
  file. A malformed `extensions` filters NOTHING rather than everything — an addon's typo must not
  present an empty picker. It is a convenience for the human, never a restriction on the addon: a
  bundle can pass any node id to `read`.
- **`pickFile` RESOLVES `null` FOR CANCEL, AND FILE MODE HAS NO "CHOSE THE ROOT" ANSWER** — a
  directory is never a valid selection there, so `null` has exactly one meaning, unlike
  `pickFolder`'s `{nodeId: ""}`. Both halves are driven in a browser, because a picker that simply
  hung also renders nothing.
