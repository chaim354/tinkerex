# Invariants — shape measurement, the Measure view (CLAUDE.md §14h)

> **This is CLAUDE.md's §14h.** It binds when you touch `app/models/previews/`, `Previews::Geometry`
> and the four formats that feed it, `measure_controller.js`, `lib/print_sheet.js`,
> `lib/shape_svg.js`, `lib/export_svg.js`, or anything that reads a `previews` row — and not at all
> otherwise. CLAUDE.md's §14h stub names fewer paths; the stub is a pointer, and this file is the
> list that binds.
>
> **The `§14h` anchor still exists in CLAUDE.md and code cites it from the preview stack** — a
> citation resolves to the stub there, which points here.
>
> **Adding a fifth format?** `docs/guides/adding-a-preview-format.md` is the walkthrough; this file is the
> set of rules it must not break.

> **FOUR FORMATS, ONE PAYLOAD.** `.lbrn/.lbrn2`, `.mage`, `.dxf` and `.svg` all measure, through
> `Previews::Geometry` — which owns the wire shape, the thinning, the circularity test and
> the job box. A format supplies **a traversal and a colour policy, nothing else**. Most rules
> below were written for LightBurn and now bind on all four; the ones that are format-specific say
> so. `measure_controller.js` branches on NO file type — a fifth format is a server-side traversal
> and not a line of JavaScript, and it should stay that way.

- **A revision number once deployed is spent, even when the change is reverted.** A stored row
  keeps the revision it was drawn at and is current when that EQUALS the renderer's, so a renderer
  that comes back to a number some deployed build stamped serves that build's output as current,
  forever. A revert never frees its number: the next bump moves past it.
  `thumbnail_revision_test.rb`'s `BURNED` table lists the spent numbers; extend it when a deployed
  bump is reverted. The same holds for every `PAYLOAD_REVISION`.
- **A change in `Geometry` must bump every format's `PAYLOAD_REVISION`, not one.** Each format
  declares its own and `Enqueue` compares it per row, so a fix to the shared `simplify` that bumps
  only `LbrnGeometry` leaves every already-measured `.dxf` and `.svg` serving the old algorithm
  forever — a finished design's content never changes. Each geometry module is
  `PAYLOAD_REVISION = Geometry::SHARED_REVISION + FORMAT_REVISION`, so the correct edit is one line:
  bumping the shared term moves all three declared constants — `LbrnGeometry`, `DxfGeometry`,
  `SvgGeometry` — and through them all four formats, because `.mage` and `.lbrn2` both read
  `LbrnGeometry`. `Geometry::REVISIONED_BY` lists them and `GeometryTest` enumerates the declaring
  modules from the code and compares, so a fifth format cannot be added without appearing there.
  - **The rule cuts on what a format emits, not on which file was edited.** The shared term is for
    a change that alters what ALL formats emit — a fix to `simplify`, a new rounding, a different
    job box. An additive helper such as `Geometry.path_curve` moves not one byte of a format's
    output until that format calls it, so the format that starts calling it bumps its own
    `FORMAT_REVISION` and the others stay put. Bumping the shared term there re-measures every file
    of the other formats for a change that cannot reach them — the opposite waste from the
    staleness the constant prevents. Ask "does this format's output move" per format; where the
    answer is yes for all of them, that is what the shared term is for. `GEOMETRY_REVISIONS`'
    absolute pins are what make either mistake visible.
- **`available?` asks whether this box has *any* path to a thumbnail — not whether it has the
  rasterizer.** `Svg` and `Dxf` gate on **resvg**, because a rasterized SVG is their only path.
  **`Lbrn2` and `Mage` are unconditionally `true`**, because both formats carry the authoring
  app's own render in `<Thumbnail Source="base64png">` and extracting it is pure Ruby. That split
  is the rule; it is not two conventions. Getting it wrong is silent and terminal: gating `Lbrn2` on
  resvg marks a file whose PNG is sitting right there `unsupported` on any box without the binary,
  while the byte-identical `.mage` renders. **A renderer with an embedded-raster path therefore also
  owns the toolchain check in its fallback** (`#outline_thumbnail`, raising `NoThumbnail` — the same
  class `Mage` and `ThreeMf` use), or a resvg-less box gets an ENOENT from inside the rasterizer
  instead of a named state.
- **`available_for?(kind)` exists only where it can answer differently from `available?`** — on
  `Svg`/`Dxf`, whose thumbnail needs resvg while the measure payload (Nokogiri + arithmetic) does
  not. `Lbrn2` and `Mage` **do not define it**: it could only repeat `available?`, and
  `Previews::Registry.available_for?` (what `GeneratePreviewJob` asks) falls through to
  `available?` for a renderer that omits it. Two test traps, both invisible on a box that has the
  binary: a test asking `available_for?("geometry")` on a box with resvg passes however it is
  implemented, so **stub the rasterizer absent or it proves nothing**; and `RendererContractTest`
  does `next unless renderer.available?`, so a renderer made unconditionally true stops skipping
  and its fixture must render with no toolchain (hence `embedded-thumb.lbrn2` beside
  `sample.mage`).
- **A MillMage `<Shape>` carries `OpIndex`, a LightBurn one `CutIndex`** — `Lbrn2.layer_index`
  reads either, and the `||` is unambiguous because no file writes both. Reading only `CutIndex`
  puts every `.mage` contour in one nameless layer; the thumbnail cannot show it (both indices fall
  through to `DEFAULT_STROKE`), only the payload, where the layer key groups shapes and keys the
  colour map.
- **MillMage layers get no colours, and that is a refusal rather than an absence.** `LAYER_PALETTE`
  is defensible only because its values were recovered from real LightBurn exports; MillMage is a
  different application with its own layer bar and no colour field in `<Operation>`. Reusing
  LightBurn's palette would be the mistake the file-supplied-colour rule below names in the other
  direction. Detected by ROOT ELEMENT, not extension, so a future MillMage emitting
  `<CutSetting>`-shaped elements cannot silently acquire the palette.
- **`Dxf.to_svg` and the DXF payload share `each_geometry`; the SVG leg cannot and says so.** For
  the three formats OUR parser draws, a second parse for measuring is §14b's `LbrnMetadata` bug, so
  drawing and measuring use one traversal. An SVG thumbnail is rasterized by **resvg**, which we do
  not reimplement, so `SvgGeometry` is necessarily an independent second reading: resvg understands
  the whole format, this parser its geometry subset, and a file using something outside it measures
  fewer shapes than the picture shows. `<text>`, `<use>` and clip paths are deliberately unparsed.
  Do not "fix" that asymmetry by giving the other three a second parser.
- **`$INSUNITS` is where a DXF becomes physical, and `0`/absent means millimetres by choice.** The
  file genuinely does not say; mm makes a header-less mm file correct, which is the common case
  (`sample.dxf` has no HEADER at all). An inches file with no header reads 25.4× small and nothing
  in the format lets us know. **Colours come from the `LAYER` table, not the entity** — an entity's
  own code 62 is usually absent or `BYLAYER`, so reading only the entity leaves nearly every real
  file colourless — and a **negative table colour means the layer is OFF**, so its geometry is
  neither drawn nor folded into the measured extent.
- **An entity a traversal cannot read is tallied, never skipped: a `case` with no `else` over a
  format's entity types (such as `Dxf.flatten`) is silent data loss.** A skipped entity never reaches `Collector#add`, so
  it is absent from the **bbox** as well as the drawing, and every reported size describes a subset
  with nothing on screen to say so — the measure-after-thinning failure below, at whole-entity
  scale. `Geometry.build(unreadable:)` → the payload's `"u"` key is the backstop, and it lives in
  the SHARED builder because any of the four traversals can meet something it cannot read. The hash
  is handed IN and filled during the yield, so `build` reads it AFTER the traversal — a version that
  snapshots the argument at the top emits an empty tally on every file with nothing going red. The
  client says so in `restingStatus()` **and** in the zero-shape branch, which never reaches it and
  is the case the mechanism exists for.
  - **Once a type becomes drawable the type-based tally stops firing for it, so a refused instance
    must be tallied explicitly and under a distinct name.** `parse_document` counts a `0`-code name
    that is NOT in `ENTITY_TYPES`, so promoting a type into that list silences the only thing
    reporting the instances still refused — and the status line then actively states that nothing
    was skipped. Hence `SPLINE(malformed)`, `SPLINE(rational)`, `INSERT(unknown-block)`,
    `INSERT(cyclic)`, `INSERT(too-deep)`, `LWPOLYLINE(bulge)`: "we cannot read this type at all" and
    "we read this one and it was broken" are different claims and must not add up into one number.
    **Every future promotion into `ENTITY_TYPES` walks into this.**
- **Never line-grep a DXF.** The format is pairs of LINES, so anything anchored on one is reading
  half a record, and `grep -E "^SPLINE$"` cannot match a CRLF file at all. Count by walking
  code/value pairs (the counting rule below).
- **A group code means different things on different entity types, so a tally or a lookup keys on
  the entity type and never on a code's presence.** `42` is a bulge on an LWPOLYLINE vertex, a
  control-point tolerance on a SPLINE (and appears on VPORT, STYLE and VISUALSTYLE records), and
  the Y scale on an INSERT. A code-keyed bulge tally reports thousands of unreadable bulges in a
  file containing none, and stays green under mutation until SPLINE becomes drawable, so the type
  check has to be right before anything makes it visible.
- **Bulges on old-style `POLYLINE` `VERTEX` records are drawn; bulges on `LWPOLYLINE` are only
  reported (`LWPOLYLINE(bulge)`).** A `VERTEX` is its own record, so `codes[42]` is unambiguously
  that vertex's bulge; an LWPOLYLINE holds its vertices as repeated 10/20 codes with an OPTIONAL 42
  each, and `parse_document` groups an entity's values BY CODE — the interleaving that says which
  bulge belongs to which vertex is gone before anything can read it. Pairing them needs a positional
  parser; until then the honest answer is the tally rather than a silent chord. **The one refusal on
  the drawn half is an arc whose radius dwarfs its chord** (`MAX_BULGE_RADIUS_RATIO`):
  r = c / (2·sin(Δθ/2)) blows up as Δθ approaches EITHER 0 or a full turn, a rounding-artefact
  bulge produces a job box orders of magnitude larger than its chord, and because a job box is a
  UNION one bad vertex takes the whole file's reported size with it.
  - **A bulge is not always outward, so "the bbox must grow" is vacuous on real data.** A fillet
    arcs INWARD and the straight edges still define the extent. On a real file assert the arcs are
    PRESENT (stub the arc path to nil and diff per shape). Pin the growth DIRECTION synthetically,
    with a semicircle AND with a negative bulge: dropping the sign draws the right radius on the
    wrong side of the chord, with a bbox of the identical SIZE.
- **`tokenize` does not scope to the `ENTITIES` section, so `parse_document` tracks sections just
  far enough to place block bodies.** Without that, a BLOCKS-section entity is yielded as a
  TOP-LEVEL shape at its DEFINITION coordinates while the INSERT placing it is dropped — geometry in
  the WRONG PLACE, drawn once however many times the file places it (a file whose ENTITIES section
  holds only INSERTs draws nothing where it should). **A test asserting only "the inserted copy
  appears" passes while the ghost still draws — assert the SHAPE COUNT.** Because every pair still
  reaches the walk, the unreadable predicate has to skip every TABLES and OBJECTS record arriving
  on the same `0`-code stream.
  - **The INSERT cycle guard tracks the recursion PATH, not a global visited set.** A global set
    draws a shared block's FIRST placement and silently drops every other one, and real files share
    and nest blocks. The depth cap (`MAX_INSERT_DEPTH`) is a SEPARATE concern — a tree doubling per
    level out of a file that grows linearly — as is the MINSERT row × column ceiling
    (`MAX_INSERT_CELLS`), where `70`/`71` let twelve bytes ask for billions of copies of a block.
- **SVG is already Y-down; DXF is Y-up and must be flipped.** Adding a flip to SVG "for symmetry
  with Dxf" turns every SVG upside down, and it still draws a plausible picture. Only a positional
  assertion catches either direction.
- **An SVG's units come from `width`/`height` over the `viewBox`, falling back to CSS px at 96 dpi**
  — which is by definition, and is what makes a viewBox-only file measurable at all. **With no
  `viewBox` the units are CSS px whatever unit `width` is written in**: the width only sizes the
  viewport and nothing maps user space onto it, so `width="100mm"` over `<rect width="80">` is an
  80 px rect, and reading it in the width's unit makes every side 3.78× too big. `%`, `em` and `ex`
  are **refused** rather than read as bare numbers. `preserveAspectRatio` `meet` uses
  **min(sx, sy) on both axes**; per-axis reports a stretch the renderer never applies.
- **Curve flattening is bounded by geometric error, never by a fixed sample count** — the same rule
  as the thinning below, one stage earlier. A fixed count undersamples a large curve, and an
  undersampled curve's chord sits INSIDE the true curve, so its bbox and its `d` both read small,
  silently. `SvgPath` subdivides adaptively; `Dxf.arc_samples` bounds relative sagitta and **rounds
  up to a multiple of 4** so a circle's axis extents are sampled exactly and `d` is the diameter
  rather than a chord.
  - **An adaptive subdivision needs a minimum depth as well as a maximum.** `Dxf.flatten_spline`
    splits each knot span against `SPLINE_FLATNESS_RATIO`, measured against the PATH LENGTH through
    the midpoint and never against the chord — on a hairpin the chord is near zero, so a
    chord-relative test divides a real deviation by nothing and calls the loop flat. A single cubic
    piece can be an S whose midpoint sits EXACTLY on its own chord and reads as perfectly flat, so
    the first split is forced (`MIN_SPLINE_DEPTH`) before the test is trusted at all.
- **`SvgGeometry` recurses into an allowlist of containers (`CONTAINERS`), not past a skip-list.** A
  skip-list naming `defs`/`symbol`/`clipPath`/… is dead code that no test can see removed, and is
  §14b's skip-list blind spot; an allowlist excludes a template element the day it is invented,
  with nobody remembering to add it.
- **`BITMAP_ALPHABET` is a `String#count` set, not a regex, and that is a fix, not a style choice.**
  The inlined-photo attribute is routinely 10–25 MB and Rails sets `Regexp.timeout` to **1.0 s**; a
  character-class regex such as `%r{\A[A-Za-z0-9+/=\s]+\z}` fails by machine speed.
  `Regexp::TimeoutError` **is** a `StandardError`, so `LbrnMetadata.parse`'s blanket rescue
  swallows it into nil metadata while `to_svg` and the payload — which have no rescue — fail the
  whole preview. `count` has no engine to time out; the `+`'s non-empty requirement moved to the
  caller.
- **Every reported number comes from full-resolution points; thinning is drawing-only.**
  `Geometry` simplifies contours to keep the payload small and computes `b` and `d` **before**
  thinning. Measure after thinning and every curve under-reports, silently, while every "does it
  draw" test stays green. `d` is the sharper case: a 0.2 mm hole thins below `MIN_CIRCLE_POINTS`,
  so measuring after would drop its diameter entirely and report a bare bounding box instead of
  "⌀0.2 mm".
- **Thinning is bounded by geometric error, never by position in the array.** `simplify` is
  Ramer-Douglas-Peucker against `SIMPLIFY_TOLERANCE` (0.01 mm). **Do not replace it with an index
  stride**: `Lbrn2.polylines` appends `BEZIER_SAMPLES` points per `B` (bezier) segment and exactly
  ONE per `L` (straight) segment, so a single straight edge shifts every later index and no vertex
  lands where a stride expects. For an `L` segment that one point IS a vertex, so a stride cuts
  corners off real mixed-geometry files. RDP keeps a corner by construction (a corner is the
  farthest point from any chord spanning it).
  - `bezier-circle.lbrn2` (`B0 1B1 2B2 3B3 0`) is an all-bezier contour, so a property proved on it
    alone says nothing about a contour with an `L` op; check it on one of those too.
- **The payload's bboxes must union to `Lbrn2.job_size`** — one traversal, so the Measure view and
  the Laser Settings panel cannot disagree; §14b's `LbrnMetadata` second-copy bug is the precedent.
  But **a union is the weakest possible form of that assertion** and cannot catch a
  measure-after-thinning bug: any per-shape error some other shape already bounds disappears into
  it. The guard with teeth is **per-shape**, on a fixture whose ellipse is not shadowed by a larger
  Rect.
- **A multi-page file is measured, drawn and sized one page at a time.** A LightBurn 2.2 save keeps
  page 1 as the root's own shapes and every other page as a root-level
  `<Shape Type="Group" SubType="Page">`, all in ONE coordinate space — so reading a page as an
  ordinary Group draws every page stacked on the first. `Lbrn2.pages` is the one reading;
  `walk_shapes` skips a page group rather than recursing into it. Four rules ride on it: **one
  `GeometryIndex` for every page**, because instancing crosses pages (a duplicated page's shapes
  are bare `VertID`s pointing at page 1's lists); **the outline fallback draws the saved page
  (`CurrentPage`)**, because that is what the embedded thumbnail pictures; **`"pages"`/`"page"`/`"pg"`
  are ABSENT on a one-page payload**, like `"u"`, so one-page payloads do not move and need no
  shared bump; and **the union rule holds per page** — a page's shapes union to its own job box,
  and to the panel's size for that page. Switching pages in the view goes through `rest()`, the one
  lifecycle reset of the selection. MillMage's page form is inferred from its binary, not from a
  save: `pages.mage` says so, and is the file to replace when a real one exists.
- **Circularity needs the 12-point floor (`MIN_CIRCLE_POINTS`), not just the radius test.** A
  square's four corners are all equidistant from its centre — as are any regular polygon's vertices
  — so radius variance alone calls every square round, and ranks a `Rect` (5 points) as *more*
  circular than a real bezier circle (49). Accepted consequence: a genuine 16-gon reports as round.
  `bezier-circle.lbrn2` pins both directions and **the square is the assertion that carries the
  weight**.
- **`each_geometry`'s 6th yielded value (`object_id`) counts non-Group `<Shape>`s, and a Text's
  `<BackupPath>` reuses its parent's** — the outline *is* the text, so alt-clicking one letter must
  report the whole word. A Group consumes no id. **Ids are distinct per object and nothing more —
  never assume contiguity**: a shape that yields nothing (a Rect without W/H, an Ellipse without
  Rx/Ry, a Text with no BackupPath) still spends a tick, so gaps are ordinary in a real file.
- **Bitmap base64 is excluded from the geometry payload, deliberately.** It is the single reason
  the payload is cheap: a measuring view needs the rectangle, not the photo. Restoring it
  re-inflates every photo-engraving file by about three orders of magnitude.
  `rake lbrn:geometry_report` is what notices — no fixture is big enough to.
- **The payload budget is reported, not paid for in accuracy, and the worst DXF's size was
  accepted.** The densest real DXF's payload is over a megabyte gzipped; that was a product
  decision, measured and accepted, not a miss. Coarsening does not rescue it — the dominant cost is
  per-shape scaffolding plus one point per knot span, not curve sampling — so
  `SPLINE_FLATNESS_RATIO` stays at 0.01: its median deviation is `Geometry::SIMPLIFY_TOLERANCE`
  almost exactly and its ~4.6°/segment matches `arc_samples`' ~5.0°, so a spline and an arc in one
  file agree about how round a curve is. A descriptor is exact at ANY flatness, so coarsening the
  sampling now only shrinks the points beside a curve the client no longer draws from them. **The
  lever that would claw size back is known and deliberately unused:** where a shape carries a
  descriptor the client draws THAT, so `p` is only a hit target and could be thinned harder there.
  Do not take it without a reason better than the number being large, and measure the hit-test cost
  before you do.
- **A corrupt document raises; an empty one does not.** `LbrnGeometry` raises `ParseError` when
  `doc.root` is nil, matching `to_svg`, so the job marks it `failed`. A document that parses with no
  shapes returns the empty payload and goes `ready`. Collapse them and a corrupt file presents as a
  working Measure view reading "No measurable geometry in this file" — a lie about the file.
- **`geometry` is the first kind to exercise the preview `kind` seam end to end.** `model_glb` is
  declared in `Preview::KINDS` but refused by `Mesh`. `RendererContractTest`'s `render_with` never sends `kind:` —
  it exercises the thumbnail path, where "must be an inline-safe raster" stays true — so it does
  not cover the geometry kind.
- **A content repoint blanks the artifact; a renderer rebuild does not.** `pending` exists so a user
  never sees an artifact of the PREVIOUS CONTENT labelled as the current file. A renderer bump is not
  that case: the stored artifact still depicts this exact file, only the code that built it moved
  on, and blanking it swaps a correct picture for a spinner for the whole render. The page polls an
  in-flight row with nothing to show and reloads once (`thumbs_controller.js`'s reload mode).
  - **The rebuild has its own status, `rebuilding`, and it is not `ready`.** A renderer bump on a
    row with a picture writes `rebuilding` (a row with none goes `pending`), so the row never claims
    "this asset IS the build these coordinates name" before the job has run, and picture surfaces
    keep showing it while measuring surfaces wait. The job's start moves `pending → processing` and
    nothing else, compare-and-set like its other writes, so it never darkens a rebuilding picture;
    a lost rebuild heals through `STALLED_AFTER` because `rebuilding` is in `IN_FLIGHT`.
- **A consumer that cannot tolerate an older build's output says so itself, by asking the row.** The
  classes are named once on `Preview`: a surface that SHOWS an artifact asks `showable?`
  (`ready`, or `rebuilding` with its old asset — a picture of this content, any build); a surface
  that MEASURES from one asks `current_build?` (`ready` only). `Files::GeometriesController#show` and the
  public poll ask `current_build?`, so they answer `pending` through a rebuild — geometry is DATA,
  an older build's payload is wrong rather than merely old, and its client polls, so pending
  resolves itself. The thumbnail is a picture: a showable row renders no poll cell at all, and
  `/files/thumbnails` answers `ready` for one. Same mechanism, opposite right answers; do not unify
  them. The two doors that hand out EITHER kind — the public payload route and the v1 API — ask
  `servable?`, which is that split by kind (`MEASURED_KINDS`), so the payload route 404s and v1
  says `pending` with no url for geometry mid-rebuild while both keep serving the picture.
  Outside the model, never compare `status` to `ready` or `rebuilding`, nor re-spell the in-flight
  set. `architecture_invariants_test.rb` refuses them in their `==`/`!=`/`when`/`%w[]` spellings; a
  pattern cannot see every spelling (`where(status: "ready")`, `status.in?([...])`, `.eql?` pass it),
  so the rule binds where the guard is blind. A literal that means one thing is not policed — the
  job's start reads `pending`, the geometry polls' terminal arm `failed` and `unsupported`.
- **A revision check in `Enqueue` is useless unless the read path asks for it.** Only something
  that CALLS `Enqueue` can act on a stale revision, and a caller that skips any node the read
  reports a row for — matching on `(kind, node_id, version_id)` alone — lets a stale row satisfy it
  and re-enqueues nothing, so a revision bump never reaches the library. Tests that call `Enqueue`
  directly cannot see this; `test/integration/web/maker_page_thumbnails_test.rb` drives real page
  requests for exactly that gap.
- **`Previews::ThumbnailMap` is the one implementation of both the revision filter and the
  backfill, and `Library::Listing` calls it rather than keeping its own.** Every thumbnail map goes
  through it — the Files page, the Models page, the project covers, `ProjectsController#show`'s two
  maps — so a new caller gets the enqueue without knowing to ask. A caller with its own copy
  regresses both ways: a missing row spins forever (`/files/thumbnails` omits a row-less node, so
  the client's `if (!entry) continue` gives up after 40 polls, still spinning) and a stale row is
  served as the current thumbnail. The enqueue belongs to the service, not the callers (§14d),
  because its inputs are what this class computes and does not expose. Two consequences to keep:
  **`from_info`'s `backfill:` is REQUIRED, not defaulted**, because its two callers disagree and both
  wrong answers are silent (`Library::Listing` must self-heal; `Files::ThumbnailsController#index` is polled
  every 2 s for 40 ticks and must not write) — guarded by driving the real endpoint, since no unit
  test of the map can see which flag an action passes; and the **renderable-only check earns its
  place at the BUDGET, not at correctness** — `Enqueue` already refuses a name no renderer handles,
  so deleting the check passes every correctness test, while `budget -= 1` runs unconditionally, so
  a wall of `.gcode` ahead of the models would spend the whole budget on files that can never have
  a thumbnail and the backlog would never drain.
- **`pending`, `processing` and `rebuilding` (`Preview::IN_FLIGHT`) are assertions that a job
  exists, and `Enqueue::STALLED_AFTER` is the only thing that ever verifies them.** `failed`
  re-enqueues, `ready` is done, `unsupported` is terminal by design — the in-flight statuses have
  no other way back, so a lost job would wedge the row forever. **The heal is `Enqueue.needs_job?`,
  and every door that holds a row must ask it** — asking "is this row current?" first
  (`current_preview`, status-blind on purpose) and skipping `call` for a row that is never reaches
  the heal. The doors: `ThumbnailMap`'s backfill, `#current_thumbnail` (file page and inspector),
  `Files::GeometriesController`'s poll and `MissingBackfill` ask the predicate of the row they hold,
  and `Public::Files::ViewState#enqueue_geometry` asks it through `call` — every one with
  `retry_failed: false`, the read doors' policy, which `needs_job?` REQUIRES rather than defaults (a
  door that forgets to choose raises). The scan enqueues nothing for an unchanged file and does not
  need to ask. **The window is what keeps the escape from becoming a stampede** (the backfill asks
  per row on every Files render, and `Files::GeometriesController` is polled every 2 s), and **the
  explicit `updated_at` restamp is what keeps the heal from repeating** — healing changes no other
  attribute and `save!` on an unchanged record is a NO-OP that leaves the timestamp alone, so
  without it every page load adds another duplicate job. All three halves are mutation-checked AT
  THE DOORS (`maker_page_thumbnails_test.rb`, `lbrn_geometry_test.rb`, `public_file_view_test.rb`,
  `missing_backfill_test.rb`), not only through `call`.
- **A job whose argument is a primary-DB row id must set `enqueue_after_transaction_commit`, because
  the job lives in a different database from the row.** Rails 8.1 defaults it to **false**, so
  `perform_later` commits to the QUEUE database on its own connection **immediately** while the row
  is still inside the caller's open transaction — and Solid Queue runs IN THE PUMA PROCESS here
  (`SOLID_QUEUE_IN_PUMA`) polling sub-second, so it wins that race. `GeneratePreviewJob`'s
  own `discard_on ActiveRecord::RecordNotFound` then makes the loss **silent**: no failure, no log,
  job marked finished, row stranded at `pending`. **Every addon save is inside a transaction**
  (`Tools::AddonsController#create`). Set PER JOB, not globally: it is a claim about that job's
  argument, and it belongs beside the `discard_on` it interacts with.
- **A preview is stale on two independent axes, and `version_id` is only the first.** It asks
  whether an artifact was made from the file's current CONTENT; `renderer_revision` asks whether it
  was made by the current CODE. With only the first, a payload change invalidates nothing — a
  finished design's content never changes — so fixed code never reaches already-measured files.
  **Change a payload → bump the renderer's `PAYLOAD_REVISION`.**
  - **A thumbnail the maker chose in the 3D viewer is stale on the first axis only.** A
    `source: "viewer"` row was built by no renderer, so a revision bump has nothing to improve:
    `Enqueue.needs_job?` enqueues nothing for it, `Enqueue.revision_current?` (behind both
    `current_preview` shapes) calls it current at any revision, and `GeneratePreviewJob`'s
    compare-and-set never writes over it. A CONTENT change still repoints it and resets `source` to
    `renderer` — the chosen angle is a picture of geometry that no longer exists.
  - **Revisions are per kind** (`Lbrn2.payload_revision(kind)`): one renderer emits both a
    thumbnail and a geometry payload, and bumping geometry must not rebuild every thumbnail as a
    side effect of an unrelated fix.
  - **`renderer_revision` is `NOT NULL DEFAULT 1`, and both halves are load-bearing.** Nullable, a
    NULL would differ from every declared revision, so adding the column would itself have
    triggered a full-library re-render; and `Enqueue` is **not** the only creator —
    `V1::PreviewsController` builds rows via `find_or_initialize_by`, which with no default
    would leave them stale forever, re-enqueueing on every request.
  - **`SCHEMA_VERSION` is not this**, and is the easy thing to bump by mistake. It is the wire
    contract the JS checks; `PAYLOAD_REVISION` is the server-side cache key. A change that moves
    every coordinate while touching no key leaves the schema alone.
  - **A renderer whose output is built by another renderer must track that one's revision.**
    `ThreeMf`'s mesh fallback calls `Stl.render`, so bumping `Stl` alone leaves every CAD-exported
    3MF (Shapr3D, Onshape, Fusion — none carry an embedded slicer thumbnail) rendering from the old
    code forever, with nothing anywhere to say so. Pinned as a RELATIONSHIP in `stl_test.rb`, never
    as two literals.
  - **A change in the Rust crate needs the Ruby-side bump, which is the half with no compiler
    behind it.** `tools/stl-thumbnailer` has no idea a `previews` row exists. Rebuilding the
    binary without bumping `Stl::THUMBNAIL_REVISION` re-renders nothing; bumping without rebuilding
    re-renders everything with the old binary. **Ship both or neither.**
  - **The thumbnailers' colours are the design system's, spelled four times and held equal
    statically.** `Previews::Palette` (PAPER/INK/MATERIAL) is what `Mesh`, `TextThumb` and
    `SvgRasterizer` paint; the crate's `BG`/`MATERIAL` mirror it, as do the CSS `--model-material`
    and Paper's `--fg`. `palette_test.rb` PARSES all of them rather than rendering, because the CI
    runner image bakes `stl-thumbnailer` at image build — a Ruby test asserting STL pixels would be
    testing that image's binary, not this checkout's crate (the crate's own `tests/render.rs`
    asserts the pixels). Every renderer of ours paints an exactly white ground: the browser
    multiplies it onto the themed card. A palette change is a revision bump in every renderer that
    paints it — `Stl` and `ThreeMf` together, `Mesh`, `TextThumb`.
- **The STL/3MF world is Z-up, in both renderers.** The formats declare no orientation, but every
  producer and consumer in 3D printing treats +Z as up (the 3MF core spec puts the build plate in
  the XY plane); a camera orbiting Y (the crate's `auto_frame`, or the Three.js default) renders every model tipped onto its side, consistently enough to read
  as a house style. A "is the frame non-blank?" test cannot see it; **only a POSITIONAL assertion
  catches this**, and it needs BOTH directions (a tall column must render tall AND a flat slab must
  render wide) or a fix that merely swapped which axis is wrong still passes. `.obj` stays Y-up —
  that is Wavefront's own convention, and guessing Z there breaks the case the per-format map
  exists to get right.
  - **The viewer moves the camera, not the model**, though three.js's own 3MFLoader docblock
    suggests the opposite (`object.rotation.set(-Math.PI/2, 0, 0)`). Equivalent on screen, wrong
    for `showDims`: the bounding box is read AFTER parse, so a rotated 10×20×30 model reports
    "10 × 30 × 20 mm" — a measurement contradicting the user's own slicer.
- **`Files::GeometriesController#show` reads the existing preview row before calling `Enqueue`.**
  `Enqueue` resets a `failed` row to `pending` and re-enqueues *whenever called* — right for a
  one-shot nudge at upload time, wrong for a poll. Unconditional, it makes the action's own
  `"failed"` branch dead code and re-enqueues a doomed render on every poll of a broken file.
  Accepted: a `failed` geometry preview is terminal until the content changes, which is honest
  because a transient byte-store failure is a `FetchError` that leaves the row in flight and
  self-heals through `Enqueue.needs_job?`, which the poll asks of the row it read once that row is
  past `STALLED_AFTER` (the `IN_FLIGHT` bullet above).
- **`Files::GeometriesController#show` rescues `RecordNotFound` locally**, because the class-level
  `rescue_from` branches on format and answers a plain `get` — html, the default with no Accept
  header — with a **302 to `files_path`**. Right for `FilesController#show`/`Files::BlobsController`,
  which render a page; wrong for a JSON poller, which would read a redirect body carrying neither a
  status key nor a 404.
- **The Measure view builds its SVG with `createElementNS`, never `innerHTML`.**
  `Previews::Svg` rasterizes precisely because the web layer refuses to inline SVG;
  constructing elements from parsed coordinates sidesteps that rule rather than excepting it.
- **Hit-testing is paint order, not geometry.** Contours are appended in DESCENDING bbox-area order
  so the browser's own topmost-wins dispatch selects the hole rather than the plate around it.
  There is no point-in-polygon code; reversing that sort silently makes every small feature inside
  a larger one unclickable, while drawing an identical picture. Pinned by `nested-plate.lbrn2` — a
  plate and a hole on a SHARED CENTRE, clicked at the SVG element's own centre so paint order alone
  decides the answer. `bezier-circle.lbrn2` cannot test this: its two shapes are equal-area AND
  disjoint, so neither ever covers the other.
- **LightBurn's layer palette is a hard-coded table, on purpose.** The Measure view draws OUR
  outlines, where the file's own render is unavailable and the alternative is flat black. The
  values are measured, not guessed: `Lbrn2::LAYER_PALETTE` marks each entry `measured` or
  `palette strip`. It is cosmetic by construction: nothing measures or decides anything from it.
- **The panel labels a layer by colour only when LightBurn named it after its index**, and the
  precedence has three arms, all load-bearing: a name its owner CHOSE wins outright; else the
  colour's name, since "C01" says nothing the swatch does not; else the file's own label
  **verbatim**. That last arm is reached whenever a file OVERRIDES a layer's colour — there is then
  no palette name — and reconstructing it as `"C#{index}"` loses LightBurn's zero padding, turning
  `C00` into `C0`.
- **A file-supplied colour gets no name.** `Lbrn2.layer_name` names the PALETTE entry for an index,
  so naming a recoloured layer prints "Blue" beside a green swatch — a label contradicting the
  thing it labels. `LbrnMetadata` returns nil there and the view falls through. The names are ours,
  not LightBurn's (it identifies layers only by number), which is why a user's own name outranks
  them.
- **The palette has one definition, server-side.** The geometry payload carries a `colors` map for
  the layers a file uses, rather than the client looking indices up in a copy — §14d's third
  extension→role table is the precedent for what a second copy does. It also means a file that DOES
  override a layer's colour is honoured without the client knowing that is possible.
- **The layer colour is an SVG presentation attribute, never `node.style`, and `.measure-contour`
  must not declare a stroke.** Presentation attributes sit BELOW every CSS rule, which is exactly
  what lets `--hover`/`--marked` recolour a contour. Set it inline instead and selection silently
  stops changing colour (only width moves); give `.measure-contour` a stroke and every layer
  flattens to one colour. Both directions are mutation-checked, and both need the COMPUTED style
  asserted — reading the attribute reports what we wrote even when a rule outranks it.

- **The selection is one state, one colour, and every click is a selecting click.** Click a
  contour and it turns red and stays red; the set (`this.marked`, `.measure-contour--marked`) is
  both the measurement and the print/export target. There is no separate "Select parts" mode or
  transient `--selected` highlight — do not reintroduce a second state. Four rules follow:
  - **A second click on a selected contour drops it.** `toggleMarks` toggles, which is what makes
    it possible to drop ONE part from a gathered set without clearing everything.
  - **A click on empty space clears the whole selection** and returns the readout to
    `restingStatus()`. **The cost is accepted, not missed**: a stray click empties the set and the
    only recovery is picking the parts again.
  - **`.measure-contour--marked` is declared after `--hover`, and that order is the whole "stays
    red" claim.** Both are a single class, (0,1,0), so source order alone decides a contour that is
    both — and a click leaves the pointer ON the contour it just selected, so with `--marked` first
    the shape you just picked sits under the hover green until you move the mouse.
    `measure_print_test.rb` asserts the computed style after a click and then applies `--hover`
    DIRECTLY, so the claim does not rest on the driver's pointer synthesis.
  - **The fixture's red and the selection's red are different numbers, and the open-contour test
    rests on it.** `sample.lbrn2`'s layer 0 paints `rgb(255, 0, 0)` and `--marked` `#d40` =
    `rgb(221, 68, 0)`. Repaint the selection pure red and "the class reached the drawn line" stops
    being distinguishable from "the line was already that colour" — a test that cannot fail.

- **`reset()` clears the selection unconditionally, and `clearMarks()` writes the resting line.**
  Guarding the clear with `if (this.marked.size)` walks past the stale state: unpick the last part
  and the readout still reads `60 × 40 mm · nothing selected` over an empty set. `clearMarks` writes
  `restingStatus()` rather than `selectionStatus()`'s empty arm because both its doors — a
  background click and Reset — mean "start again", and one state must not have two sentences
  depending on how it was reached. The empty arm is still reachable where it is honest: unpicking
  the LAST part leaves its size on screen beside "nothing selected".

- **The controller owns the stage, and `--ready` is only its projection.** `draw()` alone adds
  `measure-view--ready`, and `rest()` alone removes it. `rest()` runs from `connect()` and from
  ✕ Image, and it drops the shapes, the SVG and the selection with the class. So the class always
  means "this controller drew what is on the stage" — otherwise a Turbo Back restores a drawn,
  marked stage over a fresh controller that holds no shapes, leaving Print promising a part and
  Reset throwing. Do not argue correctness from a button being `display:none`. Two rules keep this
  true, and `measure_print_test.rb` drives both:
  - **One load generation.** A load paints only while its number is the latest, and its error
    reaches the readout on the same condition.
  - **One shared in-flight fetch.** The launch button stays clickable until the stage is drawn, so
    a second click joins the first fetch and the view is drawn once.

  `rest()` is the ONE LIFECYCLE reset of the selection, and `draw()` does not repeat it. A drawing
  can start only from a rest, so a second copy of that reset in `draw()` would be a guard no
  gesture can reach. It is NOT the only place the set is emptied. `clearMarks()` empties it too,
  on Reset and on a click on empty space. The two must stay separate: `clearMarks()` drops the
  marks and keeps the drawing, while `rest()` takes the drawing down with them. Routing a Reset
  through `rest()` would wipe the stage.

- **The drawing opens on arrival, and the poster is what shows when it does not.** A poster alone
  does not fill the stage: a LightBurn page would rest on LightBurn's thumbnail of the whole bed
  with the design small inside it, and a DXF on a 512 px server render. `connect()`
  rests and then, for every format but SVG (below), calls `open({ arriving: true })`, the same load
  the button runs, so a click during the arrival's download joins it (one fetch, one draw, by the
  two rules above). The price is the payload on every visit to one of these pages, up to well over
  a megabyte gzipped on the densest real file. Four things not to undo, each pinned in
  `lbrn_measure_test.rb` or `measure_print_test.rb` and mutation-checked:
  - **The poster stays while the payload loads, on any failure, and on a page of nothing but
    bitmaps.** A photo engraving draws as a dashed box where its poster shows the photo, so the
    arrival leaves it there (`onlyBitmaps`, on the page `draw` would show). Measure still opens it.
  - **No arrival from a Turbo preview.** A Turbo visit to a cached page connects a controller in
    the cached copy before the real page arrives; opening there polls and downloads for an
    element about to be discarded.
  - **`rest()` on connect still matters, though a drawing that lands hides its absence.** The
    arrival's draw replaces a Turbo-restored stage whether or not it was rested, so the Back test
    holds the geometry poll to see the restored page in between — the state a page whose drawing
    is still generating, failed, or is all bitmaps stays in.
  - **The paper is read on the first draw, which now follows the visit at once.** A test that
    sets or clears `measure.paper` does it before `visit`, not after; `populatePaper` never
    re-reads it on a later draw.

  **An SVG does not open on arrival, and rests on the file itself filling the stage.**
  `SvgGeometry` draws no `<text>` and no `<use>`, and SVGs commonly label their parts with text, so
  the drawing would drop the labels from the default view; the file is already a vector, and the
  drawing's only advantage over it was size. The partial reads `own_poster` ONCE (the `.svg` test
  the poster branch already made) and passes `openOnArrival: false`, so the controller still never
  names a file type. The poster sits in `.measure-own-poster`, which gives its card
  `.measure-stage`'s box (`min(100%, 78vh)` square) and the image `object-fit: contain`; the zoom
  overlay letterboxes into that same box. `measure_formats_test.rb` asserts both halves in one look
  and is mutation-checked on each.

- **`pick` composes `contourLabel` with `selectionStatus()`, which is what keeps the ⌥ hint.**
  `"part of a 2-contour object (⌥ for 30 × 10 mm)"` is the ONLY place the app says alt-click
  exists; replacing it with a bare `sizeLabel` deletes the affordance with nothing going red.
  `objectLabel` is deliberately not used there: beside `selectionStatus()`'s own "2 parts" its
  "whole object, 2 contours" is the same count twice in one line, so the arm passes the union dims
  and lets the summary do the counting.
- **The pan/click slop is in SCREEN PIXELS, not user units.** Zoomed in, one mm is many pixels, so a
  user-space threshold calls an ordinary click a drag and silently swallows the selection.
- **The print sheet's scale is `width="215.9mm"` plus a `viewBox` spanning 215.9 user units, and
  that pair is the whole mechanism.** There is no transform and no dpi constant. A px width over
  the same viewBox draws an identical-looking page at the wrong size, **on paper**, where the error
  is discoverable only with a ruler — so `measure_print_test.rb` asserts both literals AND
  separately asserts that a 60 mm part spans 60 units. "A polygon exists" is answered exactly as
  well by a polygon of the wrong size, and a print-stylesheet rule such as `transform: scale(0.9)`
  on `svg` changes the printed size without touching either literal, so pin the printed size
  against the PAGE.
  Same trap one attribute over: a unit suffix inside an SVG attribute resolves through CSS at
  96 dpi, so `font-size="3mm"` computes to 11.3386px — a header nearly four times too tall on a
  sheet that still looks like a sheet.
- **The header and calibration strips are reserved, not overlaid — the deliberate divergence from
  the `boxes` sibling**, which draws its bar over its own content because it knows that content is
  a tray plan of known extent. Measure prints arbitrary user geometry that can be anywhere, so an
  overlaid ruler lands across a part outline. The consequence is a real `<clipPath>` where the
  sibling gets away with a bbox filter — and a `clip-path` naming a missing id is **silently
  inert**, so the guard asserts the browser's own geometry (a point inside the window is painted,
  one outside is not) rather than reading the attribute back.
- **That clip and the page transform must stay on two nested `<g>`s — collapsing them prints a
  blank sheet.** `clipPathUnits` defaults to `userSpaceOnUse`, which is the user space of the
  element **referencing** the clip, not the page — so one group carrying both makes the window
  travel with the geometry. For an ordinary file whose parts sit at POSITIVE coordinates the
  translate is negative, the window lands off-paper, and the whole sheet prints **blank** — no
  error, nothing logged, on a document that is otherwise perfectly formed. The clip must be
  asserted directly: deleting the `<clipPath>` element and the `clip-path` attribute outright is a
  mutation only a clip assertion catches.
- **The printed size label comes from `sizeLabel()`, injected from the controller, never
  re-derived from `shape.p`.** Those are the THINNED drawing points: measuring from them
  under-reports every curve, and a re-derivation loses the ⌀ ENTIRELY, printing a bounding box where
  a diameter belongs — because the CLIENT HAS NO CIRCULARITY TEST AT ALL; `d` is decided server-side
  from full-resolution points. The same trap as measuring before thinning, one surface further out,
  and on the one surface a maker may read INSTEAD of measuring. Mutation-checked.
- **The print iframe is built as nodes, not `doc.write` on a markup string**, because the header
  carries a library FILENAME — user-controlled, and legitimately able to contain `<` on a
  NAS-scanned share. The `boxes` sibling can use `doc.write` because its plan carries no user text;
  copying that pattern across is an injection into a same-origin iframe with this page's cookies
  behind it.
- **`lib/print_sheet.js` duplicates the `boxes` bundle's `sheet.js` conventions on purpose** —
  same `MARGIN`/`OVERLAP` = 10, same `MAX_SHEETS` = 40, same `Sheet c,r of C×R`. That bundle lives
  in `chaim354/tinkerex-addons`, where **publishing IS the deploy and Rails is never rebuilt**
  (§14c), so importing it through the addon asset proxy would let an addon republish break a core
  file page — and would remove Measure's print button outright on OVH, which blanks
  `ADDON_SOURCE_URL`. Conventions copied, code not. If they ever must agree mechanically, move the
  pagination to ONE place; do not add a third copy.
- **A single sheet carries no `Sheet 1,1 of 1×1` label**, because there is nothing to register
  against — and both halves of that rule are mutation-checked, since an implementation that always
  labels and one that never does each pass half the tests.
- **`g` is a drawing hint and nothing measures from it.** `Lbrn2.each_geometry` and
  `Dxf.each_geometry` yield an exact ellipse/circle/arc beside the flattened points, both thumbnail
  renderers draw it, and the payload carries it as `g` so the Measure view draws the same curve the
  thumbnail does. `b`, `d` and the job box are still computed from FULL-RESOLUTION POINTS, so a
  client ignoring `g` reports identical numbers. **Absent, not null:** `"g" => nil` on every polygon
  is bytes for nothing on exactly the densest files — the ones the payload's size budget exists for
  — and the client's own check is truthiness, so a null would read as "no descriptor" while still
  being paid for.
- **Nothing infers a descriptor from the points, and that is the whole safety argument.** A shape
  gets one because the FILE said `<Ellipse>` / `CIRCLE` / `ARC` / `<circle>` / a cubic path, never
  because it measured round. `Geometry.diameter`'s accepted consequence — a genuine 16-gon reports
  as round — stays confined to the ⌀ LABEL, which is advisory. Reaching it into `g` substitutes a
  circle for a designed polygon in a file somebody CUTS. `bezier-circle.lbrn2`'s Path circle is the
  pin: `d` present, `g` a `"p"` carrying the file's own cubics, never an `"e"`. Nothing may promote
  a contour to an ELLIPSE because it happened to measure round; no `<Ellipse>` fixture can make
  that assertion.
- **The axis-aligned gate is load-bearing on both legs.** Under a rotation an SVG `<ellipse>` is not
  an SVG `<ellipse>`, so emitting one exports geometry the file does not contain.
  `Lbrn2.axis_aligned?` governs exported geometry, not just thumbnail crispness.
  `rotated-ellipse.lbrn2` carries an upright ellipse AND a 30° one, because an implementation that
  always emits and one that never emits each pass half of a one-shape fixture, and its radii differ
  (20 × 10) because a rotated CIRCLE is still an upright circle and could not tell a working gate
  from a missing one. `SvgGeometry.ellipse_curve_for` applies the same test for the same reason.
  **It binds on `"e"` ALONE and must not be widened to `"p"`** — see the cubics-only bullet below
  for why a cubic path needs no such refusal.
  - **The same refusal one transform source along: a DXF `e` or `a` descriptor is dropped under a
    non-uniform scale.** A BLOCK's contents are placed by their INSERT's affine, and only a
    SIMILARITY keeps a circle a circle — under a non-uniform scale it is an ellipse whose axes are
    turned by the rotation, and the wire's `e` form carries rx and ry with NO rotation term. There
    is no honest descriptor to emit, so `Dxf.transform_curve` emits none for those two arms:
    **dropping is always safe** — the flattened points still carry the true shape and `b`, `d` and
    the job box are computed from them — while the thumbnail draws the descriptor INSTEAD of the
    points, so a stale one is a WRONG PICTURE rather than a coarse one. A MIRROR is a similarity and
    survives, but it REVERSES an arc's direction, so the placed arc's endpoints swap; leaving `a0`
    alone draws the complementary arc — same endpoints, wrong side — and `arc_svg` writes it as-is.
  - **And `transform_curve`'s `:path` arm never drops, where its two neighbours must — the arm most
    likely to be "fixed" into a refusal by analogy with them.** An `e` or an `a` names a CIRCLE,
    which only a similarity preserves, while a cubic Bézier is a convex combination of its own four
    control points, so ANY affine — non-uniform scale, shear, mirror, all at once — maps the curve
    by mapping the points and the image is still EXACTLY a cubic. Load-bearing rather than
    theoretical: real files' splines commonly live in BLOCK definitions and reach the drawing
    through an INSERT, so a refusal copied from the neighbours would coarsen every placed spline for
    no defect at all. Mutation-checked — making it drop under a non-similarity turns the
    placed-spline test RED.
- **A 360° DXF `ARC` is encoded as an ellipse, never as an arc.** `Dxf.arc_points` turns
  `a0 == a1` into a 360° sweep whose start and end points are IDENTICAL, and SVG's rule for an arc
  whose endpoints coincide is to omit the segment ENTIRELY. An `A` command there exports a path that
  draws nothing: no error, nothing logged, a shape simply missing from a file somebody cuts.
  `Dxf.arc_svg` takes the same branch for the thumbnail. **Both thresholds are `>=`, not `==`, and
  must stay identical**: `transform_curve` carries `sweep` across a block placement unchanged rather
  than recomputing it, so a full-turn arc inside an INSERT would otherwise be a circle in the
  picture and a different shape in the measurement. **The guard that generalises asks that NO `A`
  command in the emitted SVG ends where it began**, not merely that a `<circle>` is present: a fix
  that emits the circle and leaves the dead path behind satisfies an `assert_includes` while still
  writing a segment no renderer draws.
- **An arc's wire form is centre + start angle + signed sweep, because SVG's endpoint
  parameterisation cannot be rounded.** SVG puts the centre `sqrt(r² − d²)` from the chord midpoint
  (`d` the half-chord), so an error δ in an endpoint displaces the centre by about `sqrt(2rδ)` —
  ill-conditioned near a half-turn, and worse as the radius grows: endpoints rounded to `PRECISION`
  draw a large-radius half-turn end cap, the commonest arc in a laser or CNC DXF, millimetres off
  the shape's own points. Centre-plus-angles has no such conditioning, because the client resolves
  the endpoints itself at double precision, and its error is FLAT IN RADIUS. Emitting more decimals
  is not a fix — it leaves the parameterisation ill-conditioned and needs about nine places to be
  safe at r = 200.
  - **`ANGLE_PRECISION` (6) is separate from `PRECISION` (2) because `PRECISION` is a length.** An
    angle error ε displaces a point by `r·ε`, so PRECISION's 0.005° half-step is 0.0175 mm at
    r = 200 and 0.087 mm at r = 1000 — the descriptor would again be less accurate than the points
    it rides beside. Rounding both at one constant is the same defect wearing a tidier constant.
  - **The guard must resolve the descriptor back to a curve and compare it against the shape's own
    `p` and `b`.** A test asserting the five numbers passes on any self-consistent encoding and
    cannot see a parameterisation defect.
- **The `"p"` form is cubics and lines only — `M`/`L`/`C`/`Z` and nothing else — and that alphabet
  is the whole design.** Every input reduces to it: a LightBurn `B` segment IS the cubic
  `(a, a.c0, b.c1, b)`; SVG's `C` already is one; `S` and `T` reflect the previous control point
  into one; `Q` converts EXACTLY by degree elevation (`c1 = p0 + ⅔(c − p0)`, `c2 = p + ⅔(c − p)`);
  and an `A` becomes cubics. **One segment kind is what makes an affine placement a transform of
  CONTROL POINTS and nothing else** — a Bézier is a convex combination of its own four points, so
  an affine map commutes with it. That is also why **the axis-aligned gate binds on `"e"` and NOT
  on `"p"`**: the `"e"` form carries rx and ry with no rotation term, so under a rotation or a skew
  it would export an upright ellipse the file does not contain, while a cubic path under the same
  matrix is still exactly itself. A rotated or skewed `<path>` therefore KEEPS its descriptor.
  Extending the gate to `"p"` is a needless refusal with no defect behind it; both arms are pinned
  in one test, since gating neither and gating both each pass half a pair.
  - **And the same property is why this form may round at `PRECISION` where the arc above could
    not.** Rounding a control point by δ moves the drawn curve by at most δ — 0.005 mm, at any
    radius — because there is no reconstruction step to amplify it.
- **An `A`'s cubic count is bounded by error, never by a count.** The tangent-matched fit's radial
  error is `r·(2/27)·sin⁶(θ/4)/cos²(θ/4)` — 2.7e-4·r at θ = π/2, i.e. **0.054 mm at r = 200 mm**,
  an order of magnitude worse than the `p` points beside it. **A descriptor less faithful than the
  polyline it replaces is the `tinkerex#213` defect exactly**, so `SvgPath.arc_cubic_steps` treats
  4 as a FLOOR and grows with the radius (about four under an 18 mm radius, six at 200 mm), with
  `MAX_ARC_CUBICS` = 32 as the stop against a pathological one. A fixed "≤4 cubics" passes every
  test on ordinary files and fails only on the large-radius file that needs more.
- **A contour emits a descriptor only when it actually curves.** A straight-only contour is already
  described EXACTLY by `p` (thinning only drops points within `SIMPLIFY_TOLERANCE` of the line the
  browser draws), so a path there restates the same geometry in a second encoding and is paid for
  on every contour of every file. **A mixed contour keeps ALL of its `L` segments**, because a path
  is continuous and the straight segments are how the cubics are reached — dropping them is not a
  saving, it is a different shape. `SvgPath.curved` and `Lbrn2.curved_segments` are the same
  decision on the two producer legs, deliberately not shared: each is one `any?` over a list only
  that traversal holds. DXF needs no third copy: its descriptor is decided per ENTITY TYPE, and a
  SPLINE curves BY DECLARATION. The next producer that has to ASK is the point at which they fold
  into `Geometry.path_curve` instead of becoming a third copy.
- **A rounded `<rect>` deliberately gets no descriptor, though it would come for free.**
  `SvgGeometry.rect_contours` synthesises a `d` of four `A` commands for an `rx` and hands it to
  the same parser, so the segments arrive already built — and are dropped, in the ONE place
  `contours_for` strips the third element. **That `d` is OURS, not the author's**, and a descriptor
  is a claim about what the FILE declared; extending it to a shape we constructed is a separate
  change with its own payload measurement. Mutation-checked as the one such place, and written as
  a `.map` at the call site rather than a flag on `parse`, because the decision belongs to the
  caller.
- **`SvgPath.arc_params` is shared by the sampler and the cubic emitter, so the measured points and
  the drawn curve cannot disagree about the same arc.** A second copy of SVG F.6.5/F.6.6 is §14b's
  `LbrnMetadata` bug in the densest part of the format: `b`, `d` and the job box come from the
  points while the client DRAWS the cubics, so a divergence surfaces as a picture contradicting the
  readout beside it.
- **`Dxf.de_boor` is the repeated-parameter case of `Dxf.blossom`, not a second copy of the
  recurrence.** De Boor's algorithm is the polar form with every level handed the same `u`, so
  `de_boor` calls into `blossom`: the flattened points and the extracted cubics come out of ONE
  evaluation and cannot describe different curves on the same spline. A second copy would be
  §14b's `LbrnMetadata` bug where it is hardest to notice — both copies draw a plausible spline.
  **The evaluation path is bit-identical, same operations in the same order**, which is why the
  spline-free fixtures' digests (`sample.dxf`, `plate.dxf`) did not move with it.
- **The `d` string is built from parsed numbers, never from the author's markup, and that is what
  makes it compatible with §15.** `Geometry.path_curve` takes a SEGMENT LIST of Floats the format
  module has already parsed; `round` is a method a String does not answer to and `#{}` never
  appears, so there is no door by which a filename or a `<VertList>`'s own bytes reach the output.
  On the client `setAttribute("d", …)` is a GEOMETRY attribute, not markup — it can open neither an
  element nor a URL — so this is not the inlining §15 forbids, which is about USER MARKUP reaching
  a document. **Asserted mechanically**: every `d` emitted over the real fixtures must match the
  command-and-number grammar and nothing else.
- **The descriptor roughly doubles the payload on curve-heavy files, and that was measured and
  accepted — not missed.** What makes it affordable is that after RDP at 0.01 mm the `p` points
  retain only ~2.9 per cubic, so an exact cubic costs about what its own thinned polyline already
  cost; fidelity holds, with resolved descriptors within the thinning-plus-`PRECISION` error of the
  shape's own points.
  - **The offset lever is available and was deliberately not taken**: see the payload-budget
    bullet above. A reader finding a doubled payload here should reach for it rather than for the
    descriptor.
  - **Treat a payload projection as a floor rather than a forecast**: estimates of this growth,
    even when counted through the parser, came in under the measured size, so measure rather than
    project.
  - **A descriptor can shrink the thumbnail while it grows the payload, so measure both, per leg.**
    The payload pays for a descriptor riding BESIDE the thinned points it improves on, while the
    thumbnail leg has no thinning stage and no points to keep, so the descriptor REPLACES every
    sample of a span. Do not carry the payload's arithmetic across.
- **Counting a file's text is not counting what a traversal yields.** A line-grep misses every CRLF
  DXF; counting LightBurn `B<a> <b>` ops misses that instances share geometry by `VertID`/`PrimID`,
  so the emitted cubics are several times the op count; grepping `d` attributes for curve command
  letters over-counts badly against lexing them. **Count through the parser**, on the same
  traversal the renderer uses; a text-level count is a different question wearing the same units.
- **A DXF spline's Bézier extraction is exact for degree 3 with unit weights, and refused
  otherwise.** **A degree-3 B-spline IS a chain of cubic Béziers**, so `Dxf.spline_curve` is an
  exact REWRITING of the file rather than a fit: each non-empty knot span yields exactly one cubic,
  read off as four blossom values at that span's own endpoints (Böhm's insertion done through the
  recurrence `de_boor` already runs). Nothing is sampled and no tolerance is involved. **A RATIONAL
  spline is refused** — a rational cubic is a RATIO of polynomials and an SVG `C` is a polynomial,
  so no cubic draws one, and emitting the projected control points anyway would put a curve that is
  not the file's into a picture the thumbnail draws INSTEAD of the points. **The refusal is
  TALLIED, as `SPLINE(rational)`**: `SPLINE` is in `ENTITY_TYPES`, so the type-based tally no longer
  fires for it and a silent drop would leave the status line stating that nothing was skipped.
  Rational splines are rare in real files, so the fixture has to MAKE one rather than find one.
  - **The rational test reads the homogeneous control points, not the file's code 41 or its
    rational flag.** `Dxf.homogeneous` IGNORES a weight run that does not match the control points
    one for one, and a non-positive weight, substituting 1.0 — so such a file DRAWS the unweighted
    curve, which a cubic spells exactly. Reading the raw weights would refuse a descriptor for a
    curve with no rational component left in it; reading flag 70's bit would refuse on a CLAIM the
    file makes about itself. `hcp` is what was actually evaluated, so the refusal and the drawing
    cannot disagree.
  - **A degree other than 3 gets no descriptor and is deliberately not tallied** — only what the
    wire form STRUCTURALLY cannot express is a shortfall worth reporting, and neither omission is
    one. A degree-1 spline IS its own control polygon, which `p` already carries EXACTLY, so the
    curved-contour rule above refuses it on its own terms. A degree-2 spline elevates to a cubic
    EXACTLY (`Geometry.path_curve`'s own `Q` conversion), so it is a feature not yet written rather
    than a refusal. Tallying either would report a shortfall that did not happen, which is the same
    lie as hiding one that did.
- **A revision is bumped once per shipped change, not once per edit.** A revision exists to
  invalidate STORED artifacts; a change redefined again before any deployment served it has nothing
  to invalidate, and a second bump would re-measure every payload in the library for a form no row
  holds. `SHARED_REVISION`'s own log says so beside the number, which is where a later reader looks
  before deciding a bump was missed. (A deployed number is still spent — the first bullet above.)
- **Both DXF revisions move together whenever `each_geometry` changes**, because that one traversal
  feeds the thumbnail AND the payload: `Dxf::THUMBNAIL_REVISION` and `DxfGeometry::FORMAT_REVISION`
  both, and **never `Geometry::SHARED_REVISION`**, which would re-render every `.lbrn2`, `.mage` and
  `.svg` payload for a DXF-only change. **A revision tracks what the renderer does to REAL files,
  not what the fixtures happen to hold**: `sample.dxf` and `plate.dxf` hold no spline, no BLOCKS
  section and no non-zero bulge, so their digests stay still across changes that redraw many real
  DXFs. `entities.dxf` is what makes the digest guard able to fail: one two-span degree-3 SPLINE, a
  closed POLYLINE with equal and OPPOSITE bulges, a BLOCK placed by an INSERT at a non-zero offset,
  and a full-turn ARC, with a `999`-comment header saying what each part pins. A change to an
  entity `entities.dxf` contains should move its digests while the two narrow fixtures' stay still
  — a move there means the change reached geometry it has no business touching; a change to an
  entity it does not contain will not move them, which is the signal to add that entity to the
  fixture. A fifth entity type gets a fifth part of
  that fixture, not a fourth fixture; add a fixture the moment a guard's subject is not represented
  in what it scans.
- **The element a shape draws as has one definition, `lib/shape_svg.js`, and it writes no
  presentation.** Three callers want three presentations of one shape — the Measure view's class +
  layer colour under a transparent hit twin, the print sheet's black 0.2 mm, the exporter's layer
  colour at 0.1 mm — so the shared module picks the ELEMENT TYPE and the geometry attributes only,
  and each caller applies its own. `el` and `unionBox` live there and `print_sheet.js` RE-EXPORTS
  both, which keeps `measure_print_test.rb`'s pin of `el`'s mis-call guard working;
  `measure_controller.js` has no `unionOf` copy. **A circle gets `<circle>`, not an `<ellipse>` with
  equal radii** — both draw the same picture, but the export's destinations are a vector editor and
  a CAD sketch import, where `<circle>` is the unambiguous primitive and an ellipse may arrive as a
  spline. **And the resolved arc endpoints go out UNROUNDED**: rounding them here rebuilds the
  ill-conditioning the wire form exists to remove, one layer further out.
- **The hit twin is always a polyline from `shape.p`, even under an arc or a `"p"` path.** It is an
  invisible 8 px target, so approximating the curve costs nothing visible and keeps the twin one
  element. Build it from the points, never by reusing the visible node's `points` string — the
  visible node does not necessarily have one.
  - **A twin is for an open contour only, and a closed `"p"` path is its own target because of its
    `Z`.** `.measure-contour { fill: transparent }` fills a `<path>`'s CLOSED subpath exactly as it
    fills a `<polygon>` — so the closing command is not cosmetic, and a descriptor that omitted it
    would draw an identical picture while silently reducing every closed curve to a stroke-only
    click target. `measure_formats_test.rb` clicks `curves.svg` in its interior for that reason.
- **A contour is not necessarily a `<polygon>`, so `points` is not a general way to ask one where
  it is.** A test harness reading `[:points]` off whatever `.measure-contour` it found gets **nil**
  for a `<circle>` or `<path>` and fails with a misleading "the fixture or the draw changed". Ask
  each element kind for its own geometry (`circle` cx−r, `ellipse` cx−rx, `path_min_x` for a
  `<path>`, else the `points` parse) and answer **nil** for anything else, so the caller reports a
  missing contour rather than raises. Select by CLASS, never by tag; `.measure-contour--hit` is a
  different token, so widening never matches the twin.
  - **`<path>` is the common case, not the exotic one**: every bezier Path in the fixture corpus
    draws as one. `path_min_x` (in `lbrn_measure_test.rb` and `measure_print_test.rb`) reads the
    minimum of the CONTROL POLYGON — a bound, which is all a helper telling contours 30 mm apart
    needs, and exact wherever the leftmost point is a node. **It returns nil for any command outside
    `M`/`L`/`C`/`Z`**: an arc's flags sit among its numbers and would be averaged into a coordinate.
    A print-sheet assertion that counts `g polygon` reads a printed curve as a MISSING PART.
- **The export is normalized to the origin and its canvas size is the part size.** `width="{w}mm"`
  plus a viewBox spanning the same `w` is the ENTIRE scale mechanism — the same pair the print
  sheet uses, no transform and no dpi constant — so a px width draws an identical-looking file that
  is silently the wrong size in an application that will cut it. ONE translate for the whole
  selection, so several selected parts keep their relative positions; and normalizing at all is
  what stops a part pulled out of a 1200 mm sheet importing as a speck in an empty canvas. The root
  is created IN the SVG namespace so the serialiser writes `xmlns` itself; never ALSO
  `setAttribute("xmlns", …)`: the XML serialization algorithm would declare it twice, which is
  also why `print_sheet.js#sheetDocuments` strips the attribute.
- **The export uses the layer colour where the print sheet uses black, and that divergence is
  argued.** The sheet is black because a mono printer turns a layer palette into indistinguishable
  greys, on the one artifact whose job is to be measured and cut against. A file has no such
  constraint, and LightBurn maps stroke colour back to layers on import.
- **`lib/export_svg.js` builds the document and the controller builds the Blob.** The same split
  `print_sheet.js` draws between `renderSheet`/`sheetDocuments` (pure) and `buildPrintFrame` (not):
  the pure builders return documents, and the controller owns the Blob, the NAME and the DOOR for
  all of them — a download, or **Save to library** through the same two-door upload flow every
  other upload takes (`uploadPortFile` on share/s3, `uploadChunkFile` on chunk_remote), into the
  source file's own folder as `<base>-parts.svg` / `<base>-print.svg`, never a third door. That
  split is what lets the export be asserted as a STRING: headless Chrome here has no configured
  download directory, so the system test shims `URL.createObjectURL` and
  `HTMLAnchorElement.prototype.click` instead of looking for a file on disk. An empty selection
  REFUSES rather than writing a 0 × 0 mm document — that opens in every viewer showing nothing,
  which reads as "the export is broken" rather than "you selected nothing", and the caller has a
  readout to put the message in.
- **The SVG button's visible text is constant and its accessible name is not.** The actions bar
  carries enough controls (paper, Print, Save sheet, Download SVG, Save SVG, Reset, ✕ Image, the
  mm/in toggle) that a second count-bearing label beside "Print 3 parts" is noise — but a button
  must not lie about what it does, so its `aria-label` AND its `title` are written from the same
  `targetNoun()` the Print label uses, by the same refresh — the Download/Save SVG twins and the
  Print/Save sheet pair — and the ERB's at-rest literals are that same string with the noun `all`,
  so all of them can only drift together. The text reads "Download SVG"; constant is a claim about
  the count, not about the wording, so `measure_export_test.rb` asserts the text on BOTH sides of a
  selecting click.
  **`targetShapes()` and `targetNoun()` are the ONE definition of the precedence, which is two
  arms** — the marked set, else the whole file. Selecting IS the measuring click, so a selected
  contour is a one-part set and the button reads "Print 1 part"; a third arm for a separate
  selected contour would be two answers to one question. Do not write the precedence out again in
  `print()` or `refreshPrintBar()`; the exporter uses the same two functions.
- **The mm/in toggle changes words, never geometry.** The payload is millimetres and stays so;
  `measure_controller.js#length` is the ONE place a payload number becomes text, and it converts
  there and nowhere earlier. The **SVG export and the print sheet's scale do not read the unit** —
  `width="{w}mm"` over a viewBox is the whole scale mechanism of both, so routing the toggle into
  either changes the physical size of a file somebody cuts. The sheet's size LABELS do follow it,
  through the injected `sizeLabel` (the paper and the readout must not disagree — the printed size
  label bullet above); the calibration ruler's "100 mm" does not, because it certifies the scale
  rather than reporting a part. A measurement line is kept as the CLOSURE that wrote it
  (`setReadout`), so a flip rewrites the line on screen; every plain `setStatus` drops it, so a flip
  can never resurrect a measurement over a save notice or a refusal. The remembered choice is
  checked with `Object.hasOwn`, not `UNITS[saved]`: a stored `constructor` answers truthy off the
  prototype and prints `NaN`. Guard: `test/system/measure_units_test.rb`, every test of which first
  asserts `mm` is pressed. A leaked `in` would turn other files' `mm` assertions red, and what
  prevents it is Capybara's own reset, which clears localStorage between tests.
- **A flat file's size has one measurer, `Previews::Dimensions`, and it adds no reading of any
  format.** An SVG's size is its Measure payload's job box; a DXF's is measured in `Dxf.drawing`,
  the walk that draws its thumbnail, and pinned equal to `DxfGeometry`'s job box; LightBurn's and
  MillMage's are `Lbrn2.page_metadata`, as their panels always read. The thumbnail rows of all four
  store the same Hash (`"job"`, and `"pages"` for a multi-page file), which the facts list and the
  Material estimate tool read through one `from_metadata`. A change to what is stored on a
  thumbnail row is a per-kind THUMBNAIL bump, with no geometry bump unless a payload moved. An SVG
  thumbnail row stores `SvgGeometry`'s job box, so a change to what that box measures must bump
  `Svg::THUMBNAIL_REVISION` as well as `SvgGeometry::FORMAT_REVISION`.
- **The delegate rasterize carries no metadata.** `Svg.render` stores an `.svg` file's size;
  `Svg.rasterize` is what Dxf, Lbrn2 and Mage call for an SVG they generated, and it must stay
  metadata-free: a size measured off a generated document describes that document. Their own
  `render` merges their metadata over the result, which is exactly why `svg_test.rb`'s
  "the bare rasterize carries no size" is the only assertion that can see this break.
- **The DXF thumbnail measures in its own lex.** Calling `DxfGeometry` from the thumbnail path
  would lex the file twice per render; `dxf_geometry_test.rb` counts one.
- **Metadata holding only a size is not a recipe.** `files/show.html.erb` draws a Laser or CNC
  panel only when `Dimensions.recipe?` — anything besides `job`/`pages` — because an SVG's size-only
  row would otherwise draw an empty "Laser settings" panel. `layers` is not the test: LightBurn's
  metadata compacts it away on a file with no layers.
