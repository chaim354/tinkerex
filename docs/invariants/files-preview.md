# The file-type vocabulary and the preview surfaces

§14d/§14b material for the Files pages, the preview renderers and the thumbnail poll. Read this
before touching `app/models/file_attachment.rb`, `app/models/previews/`,
`app/controllers/concerns/file_preview.rb` (`preview_kind`, `viewer_for`), `FilesController#index`,
`app/models/library/listing*` (`Library::Listing`, what the Files page lists),
`Files::ThumbnailsController`, `app/views/files/`, `app/javascript/controllers/thumbs_controller.js`,
or `Node`'s display scopes.

## ONE file-type vocabulary, and it reaches the RENDERERS too

`FilesHelper::EXT_FAMILIES` is **derived** from `ROLE_BY_EXT`. `FilePreview#preview_kind`'s `:text`
branch and `Previews::Registry`'s TextThumb entries are **both** `FileAttachment.text?` /
`TEXT_EXTENSIONS`. **Add an extension in `ROLE_BY_EXT` only.** A second hand-kept list drifts, and
an extension the Registry misses gets the source viewer and a **blank grid cell** — `Enqueue.call`
returns nil for a name no renderer claims, so no row is ever created — with nothing red, because no
test spans the two layers and each table looks right alone.

**`ROLE_BY_EXT` is the SEED of the filing map, not the filing map itself.**
`Project::Folders.folder_for(user, name)` reads `FilingRule::Lookup.for(user)`, a per-user table
seeded once, on the user's first read, from `ROLE_BY_EXT` (extension → role) and `ROLE_FOLDERS`
(role → folder), then edited on the Shelves page (`/settings/shelves`). An extension still needs a
`ROLE_BY_EXT` entry to be seeded with any folder at all (without one it answers only `"other"`), so
`ROLE_BY_EXT` is still where a new extension's file-type identity is decided; only the filing
destination is the user's to override afterwards. `default_folder_for(name)` is the pure function
(no user, no override), kept for the seed and for a caller with no user in hand.

**`cnc_design` and `gcode` are two ROLES sharing one folder (`cnc/`)**, as `instructions` and
`document` share `docs/`. `mage` (MillMage) is `cnc_design`, `lbrn` (LightBurn v1) is `laser` beside
`lbrn2`, and `ai` (Illustrator) is `vector` beside `svg`/`dxf`. A role is what
`Model::Intake::EXCLUDED_ROLES` denies a model and what a panel heading reads, so the CNC *project*
and the toolpath it exports must not share one.

**`.heic`, `.heif`, `.tif` and `.tiff` are `image` by role and NOT inline, and the two lists differ
on purpose.** They file into `images/`, the photo door takes them and libvips thumbnails them
(libheif is in the shipped image), but no browser this app targets renders them as `<img>` bytes.
`FileAttachment::INLINE_IMAGE_EXTS` (`inline_image?`) is the browser's list: `preview_kind`'s
`:image` branch and every surface that embeds raw bytes (`projects/_hero`, `public/projects/_page`,
`models/_hero_poster` and the model page's gallery) ask it, never the role — a role-keyed check
renders a broken picture for a `.heic` cover. `ico` is inline and not a role, for the same reason in
reverse.

**`.ai` is registered to the PDF renderer by name and retracted by content.** An `.ai` saved with
Illustrator's default "Create PDF Compatible File" begins `%PDF-` and pdfium renders its page 1; one
saved without it is PostScript nothing here opens, and the name cannot tell them apart. So
`Previews::Pdf::MAGIC` is checked at byte 0 as the FIRST statement of `render` — **not in
`available?`, which takes no bytes** — and a miss raises `GeneratePreviewJob::Unsupported`, never a
failure: `failed` is what `Previews::Enqueue` re-enqueues, so a PostScript `.ai` would wear an error
badge and re-render on every scan forever. The check is on the bytes, so a `.pdf` that is not a PDF
is terminal `unsupported` too, deliberately. `preview_kind` answers `:thumbnail` for `.ai`, **not**
`:pdf`: that branch embeds the bytes for the browser's own viewer, which downloads a file named `.ai`
instead of rendering it. The role stays `vector` (a role is where a file files, not whether it
renders: stated under `:model3d` below).

Three consequences of the one table:

- Every extension must satisfy `FilesController::EXT_RE` (`/\A[a-z0-9]{1,8}\z/`) or it renders a
  filter chip that links and **silently does nothing**. `markdown` is the bound, at exactly 8.
- The `role` column is **behavioural** — cover-image selection reads `image`/`model`, and
  `Models::AttachmentsController` dispatches `ExtractPdfMetadataJob` on `instructions`, so `pdf`
  must stay `instructions`. The importer reads the same table: `models/new` hands
  `importer_controller.js` the whole of `ROLE_BY_EXT` (it posts the cover it picks), never a copy of
  its own. The server still re-derives the stored role.
- **Stored roles follow the table by one rule, not by a migration per widening.** `role` is written
  with the row, so a row attached before `ROLE_BY_EXT` learned its extension says `other`.
  `FileAttachment.classify_unclassified!(user)` re-reads a user's `other` rows against today's table
  and rewrites the ones it now names: daily for every user (`ClassifyAttachmentRolesJob`,
  `config/recurring.yml`) and on demand with `rake maker:classify_roles` right after a widening
  deploy. So the ROLE half of a widening is the table edit alone — no re-derive migration. **`other`
  is the only value it rewrites**: every other value is a decision (a photo door's `image`, a v1
  client's post) and is never rewritten. Still needing a migration: a RE-classification (a role
  changing from one non-`other` value to another), an extension removed from the table, and the
  per-user FILING map, whose existing users need a top-up migration per widening because
  `FilingRule::Lookup.seed!` is guarded by `exists?`.

## `:kicanvas` is a preview kind with NO `ROLE_BY_EXT` entry behind it, on purpose

`FilesController::KICANVAS_EXTS` (`kicad_sch`, `kicad_pcb`, defined in `FilePreview` beside
`preview_kind`, as `MEASURABLE_EXTS` is) is written out because neither extension can earn a
`ROLE_BY_EXT` entry: both fail `EXT_RE` (an underscore, and nine characters against eight). Adding
one anyway would render a filter chip that links and does nothing.

**The filing map has its own, wider key rule, and the split is the point.** `FilingRule::KEY_RE`
(`/\A[a-z0-9_]{1,12}\z/`) admits `kicad_sch`/`kicad_pcb`, so both carry a FILING destination (`pcb`,
seeded from `FilingRule::Lookup::BEYOND_ROLE_BY_EXT`) and still no ROLE. `EXT_RE` is untouched and
`ROLE_BY_EXT` must still meet it. A filing rule renders no chip and grants no role — it answers only
"which subfolder" — which is what lets it carry a key the vocabulary cannot. `KEY_RE` is not a
drifting copy of `EXT_RE` but a different question with a different bound; `filing_rule_test.rb`
asserts both directions in one test.

That absence also keeps a `.kicad_sch`/`.kicad_pcb` file off the thumbnail poll for free:
`Previews::Registry.for_filename` (what `_grid.html.erb`/`_list.html.erb` check before wiring
`thumb_cell_data`) has no renderer for either, so both render as a plain name/badge. The type
filter's chips exclude them independently: `Library::Listing#ext_facets` drops anything failing
`EXT_RE`.

The renderer is KiCanvas in the browser (vendored, `vendor/javascript/kicanvas.js`) — the one preview
kind with no `Previews` renderer behind it, by design (KiCad rendering on the server is out of
scope). `FilesHelper#kicad?` reads `FilesController::KICANVAS_EXTS` rather than a second copy, so
`projects/_schematics.html.erb` and `preview_kind`'s `:kicanvas` branch can never name different
formats.

**A `controls="basic"` embed makes Chrome fetch `<page dir>/$$:0:$$` once, and that is upstream's
bug, not the page's** (`tinkerex#252`). KiCanvas's `html` tagged template puts a `$$:<i>:$$`
placeholder in an SVG `<use>` href that fetches on creation, before the real href lands; the request
404s and the icon renders. Linux Chrome logs it at SEVERE and macOS Chrome does not, so a developer
on a Mac will not see the error; the phone sweep ignores exactly that
message (`WebHelpers::KICANVAS_PLACEHOLDER_FETCH`) and nothing wider. The fix belongs in
`bin/build-kicanvas` (a `Literal` around the href) or upstream; do not route the placeholder to a
204 to hide it, and do not widen the ignore.

**KiCanvas calls no third party, and `bin/build-kicanvas` is what keeps that true.** Upstream's
`kicanvas-embed.ts` appends a Google Fonts `<link>` on load, which sends every visitor's browser to
Google and breaks the CSP (`style-src-elem`, `font-src`), and the resulting reports overrun
`CspReportsController`'s rate cap and fail the sweep's console check at random. The build deletes the
`<link>` and sets the embed's `:host` font to `inherit` (`--font-ui`). The icon font is
`@material-symbols/font-400` at a pinned version, shipped whole and declared by an `@font-face` in
`application.css` — never subset, because a subset missing one ligature draws that icon's name as a
word. Three things not to undo:

- **The fix is never a wider CSP or a higher report cap.** Both hide the call from the very log the
  "collect, then enforce" plan reads (`config/initializers/content_security_policy.rb`).
- **The build refuses an artifact that still names `fonts.googleapis.com`, `fonts.gstatic.com` or
  Nunito, or that no longer asks for `"Material Symbols Outlined"`.** If upstream renamed the family,
  every icon would be spelled out as a word, with nothing red anywhere.
- **`kicanvas_test.rb` records `securitypolicyviolation` events from the first byte**, through a
  listener installed over CDP (one added after `visit` would race the module). It asserts that none
  fire, that nothing is fetched cross-origin, that the icon font comes from `/assets/`, and that
  every font icon is exactly 1em wide (without the font, an icon's name is drawn wider).

## `:gerber` is `:kicanvas`'s MIRROR IMAGE — same shape, opposite answer on one question

`FilesController::GERBER_EXTS` is **derived** from `FileAttachment::ROLE_BY_EXT`'s `pcb` role, where
`KICANVAS_EXTS` is written out, because every Gerber extension **passes** `EXT_RE` and the KiCad two
cannot. (They can carry a FILING rule through `FilingRule::KEY_RE`, never a role.) **Add a Gerber
extension in `ROLE_BY_EXT` only** — the filing rules, the type-filter chips, the thumbnail renderer
and this branch all follow from it, and a second literal list in the controller is the drift §14d
exists to stop. So Gerbers get a type-filter chip, a `Type` column value and `role_for` → `pcb`,
which files a board's layer set into `pcb/` instead of scattering it through `other`. The interactive
render is `vendor/javascript/tracespace.js`, offered by the file page's `:gerber` branch and nowhere
else; the server thumbnail is the same tracespace build (below).

**The `pcb` role is deliberately NOT in `TEXT_ROLES`, and `preview_kind` returns `:gerber` BEFORE
the text branch.** A Gerber layer is plain ASCII and a `.gbrjob` is JSON, so either mistake alone
renders a source viewer where the board should be. The role's absence is the real guard (it also
keeps `TextThumb` from claiming them); the early return is the one that reads.
`test/controllers/files_controller_preview_kind_test.rb` asserts on the CONSTANT, because asserting
through `preview_kind` alone would stay green while `pcb` was added to `TEXT_ROLES`.

**A `.gbrjob` is read on the server, and so is a zipped export** — the only two preview inputs the
server opens. `GerberSets.job_layer_names` opens the job file through the port (one read, bounded by
`READ_LIMIT` and the catalog's size column) to learn which layers the export claims. Every failure
(unreadable, unmounted, invalid JSON, no `FilesAttributes`, names nothing this folder holds)
collapses to nil and falls back to "every Gerber in the directory". `Path` is matched by
`File.basename` against the rows already in hand, **never resolved as a path**: exporters write any
prefix, and resolving would reach outside the folder or land on a repeated name.

**A zipped export is a board of its own, and the server only lists it.** CAM tools hand a board over
as a `.zip`, so `GerberArchive` makes it a board where it lies, without unzipping into the library.
**One bounded port read per archive, judged on the catalog's own `size` column FIRST**
(`GerberArchive::READ_LIMIT`, 16 MB; past it the zip is never opened; an unknown `size` is refused,
never read, since `nil.to_i` would pass the bound). The answer is cached in `Rails.cache` by
`(node_id, content token)` with **a nil from the BYTES cached too** (a zip of firmware stays
known-not-a-board until its content changes) — **and a nil from the PORT never**. The port's
`FetchError`/`NotFound` are rescued OUTSIDE the fetch block, because activesupport writes a nil
block result unless `skip_nil`: rescued inside, an unmounted share is cached as "not a board" for 30
days under a key that does not move when the share returns, and `Project::Intake` files the zip as
source. Changing what is cached means bumping the cache namespace (`GerberArchive::CACHE_NAMESPACE`,
now `-v2`) so stale entries are retired. The token
is `content_hash` or `current_version_id`, read off the catalog's two columns rather than a second
`stat`.

**rubyzip LISTS and never extracts; JSZip in the BROWSER does** (§15 — Rails serving extracted
layers would put bytes through the control plane, and the browser must fetch the zip to render it
anyway). The server keeps the members whose extension is in `GERBER_EXTS` and hands the browser
their PATHS; `gerber_controller.js` fetches the zip once through the download URL and names each
member by its **BASENAME**, which is what tracespace identifies a layer from. An inline `.gbrjob`
member picks the stack **downward only**, matched by basename, with every failure falling back to
"every layer in the zip". **A zip is never merged with the loose layers beside it**: an export is
complete, so a zip beside a loose set is TWO boards.

The zip's **own file page IS the board** (a stackup with Top and Bottom, like a `.gbrjob`'s).
`preview_kind` stays **NAME-ONLY**; `FilePreview#viewer_for` decides the zip branch by a READ.
**Filing reads the zip, and the vocabulary does not**: `zip` stays role `source_archive` (what
`preview_kind`, the badge and `ROLE_BY_EXT` answer), but `Project::Intake#place` asks
`GerberArchive.for` about a `.zip` loose at a project's ROOT and files a board into the Gerber-layer
folder (`pcb/` by default). It is the ONE filing decision in that class that reads bytes, and it uses
the same bounded, cached reader the page does, so the sweep and the page cannot disagree about what a
board is. A zip already in a subfolder is never moved. The rule is stated in three places that must
change together: `GerberArchive`'s header, `FilesHelper#gerber_archive_entry` (the ONE wire shape,
built by `FilePreview#viewer_for` for both file pages), and `gerber_controller.js`'s `filesFor`.

**`viewer_for` IS ONE ANSWER, ASKED BY BOTH FILE PAGES**: the kind, the layer list and the
single-or-stackup choice, with only the user and the URL builder the caller's. Spelled out per
controller, a change to one page goes unnoticed in the other.

**A Gerber is a file like any other on the project pages, and the board renders only on its own file
page.** A layer's page shows that layer; a `.gbrjob`'s and a zip's page show the board; **a loose set
with no job file is one layer per page**, deliberately — the per-folder Fabrication panel that
grouped loose sets is gone and is not to be rebuilt. What remains of `GerberSets` is
`job_layer_names`.

**A public project gets the board on the same terms**: the layer's, the job file's or the zip's own
page, at `/u/:handle/:slug/files/:id/view`.

**A `.gbrjob`'s SIBLING WALK IS ONE ANSWER AND THE URL IS THE CALLING PAGE'S.**
`FilePreview#viewer_for` takes a `url:` lambda and hands it to every arm, `gerber_layers_for`'s
sibling walk among them, so the two pages cannot disagree about which layers a board HAS — only about
how to address one. The private lambda never refuses; the public one is
`Project::Publication#layer_url_for`, which asks the same `permits?` that `deliverable!` asks and
answers **nil** for a node this project does not publish. **ALL THREE arms drop the refusal** — the
job arm `filter_map`s, the single-layer arm and the zip's archive arm `.compact` — so a board renders
WITHOUT an unpublished layer instead of pointing a visitor at a URL the byte route would refuse, and
**a board built entirely of unpublished layers is no board**, not board chrome around a null layer
(`[nil]` is not empty). `public_file_view_test.rb` asserts both halves on all three arms, with the
public builder made to refuse.

**THE STAGE'S PAN, ZOOM AND FIT ARE `app/javascript/lib/svg_pan_zoom.js`, SHARED WITH THE MEASURE
VIEW — never a second copy** (§14d, "a verb more than one controller performs gets a named
service"). Two things a later editor can undo by accident: the module needs
`preserveAspectRatio="xMidYMid meet"` on the element it is handed, which EVERY caller sets and the
module does not; and `.gerber-viewer .model-viewer-stage svg` carries **`touch-action: none`**,
without which the browser claims a two-finger gesture for its own scroll and the pinch handler never
fires at all. **No Measure system test drives a wheel or a drag**, so `test/system/gerber_test.rb`'s
zoom, pan and Fit cases are the only pin the shared maths has.

**A RESTING PICTURE OPENS BIG ON THE SAME MODULE — the third caller, never a lightbox library.**
Every picture a file page rests on (the `:image` branch, `_static`'s render, and the posters of
`_measure`, `_model3d` and `_gerber`) is rendered by ONE sub-partial,
`files/viewers/_zoomable.html.erb`, which keeps the wrapper (`.render-card`, or `.image-zoom-frame`
for a photo) and the `img.preview-image` the tests and the addon bundles know, and adds a click,
Enter or Space that opens a native `<dialog>` the size of the window (`image_zoom_controller.js`).
The picture goes on the stage as an SVG `<image>` whose user space is the poster's laid-out box, so
`installPanZoom` moves it unchanged; `zoomBy` (the + and − buttons) works under the wheel's clamp.
Four things not to undo: **the overlay reads the poster's src at open and fetches nothing** (on a
visitor's page it names no URL — the partial takes `src` as a strict local and sits under the seam
guard's scan of this directory); **a render's stage takes the card's ground, isolation and
multiply** (design-system.md rule 5), a photo's the page's; **`touch-action: none` on
`.image-zoom-stage svg`**, for the pinch; and **connect rests the element** — a Back with the overlay
open leaves Turbo a clone whose dialog carries `open`. A broken poster does not open: `decode()`
says so, where a 0 x 0 natural size cannot. For a LightBurn, MillMage or DXF file the Measure drawing
replaces the poster on arrival (measure-view.md). `test/system/image_zoom_test.rb` drives real wheel
and drag input and the visitor's page.

**A LAYER TOGGLE RE-COMPOSES FROM THE ONE `renderLayers` RESULT AND NEVER RE-FETCHES.**
`gerber_controller.js` keeps that result and hands `renderBoard` a **filtered `layers` list**, so
hiding a layer costs a re-compose — not a fetch, a parse or a plot. Hiding every layer renders an
empty board and is allowed. The current view survives a toggle **and** a Top/Bottom switch, both of
which replace the whole `<svg>`: `home` is read off the FIRST render and kept, because re-reading it
per render would make `Fit` mean "the current picture's box", which for a board with its outline
hidden is not the board.

**THE VIEWER WEARS THE 3D VIEWER'S CHROME AND FETCHES NOTHING UNTIL LAUNCHED.** The `:gerber` branch
is a `.model-viewer.gerber-viewer`: at rest the server-rendered thumbnail, a sentence and the Download
button with a `View layer` / `View board` button, then the same stage and bar as `:model3d` — dims,
Fit, Fullscreen, ✕ Image — plus Top/Bottom and one toggle per layer for a stackup. The
`.model-viewer*` classes are defined once in `pages/preview.css`; `.gerber-viewer` adds only what an
`<svg>` stage needs (`color`, the grab cursor, `touch-action: none`, a wrapping bar).
`model-viewer--ready` goes on BEFORE the fetch (the stage must have a size when the SVG lands).

- **✕ Image KEEPS the parsed render**, so re-opening is a re-compose and no fetch — pinned by the
  resource timeline in `test/system/gerber_test.rb`.
- **A relaunch during the first fetch joins it**: `load()` shares ONE in-flight promise and adopts
  `this.ts`/`this.rendered` only behind its generation check, so two renders never race to own the
  stage and the layer toggles; otherwise a toggle says "hidden" over a layer still drawn, silently.
- **The dims are the board's size in mm, taken off the RENDER, never off the painted `<svg>`**:
  `renderBoard` — every "View board" page — writes no `width`/`height` onto its SVG. The FIRST
  layer's `properties.width`/`.height` are the board's extent in both branches (`mm` or `in`,
  converted); `load()` reads it once per render.
- **The layer toggles are built by the controller** (their labels are tracespace's `type`/`side`,
  unknowable before the parse) and read their state off the hidden set, so a layer hidden before ✕
  Image stays hidden after; Fit, Fullscreen, ✕ Image and the side buttons are in the template.
- A Turbo-restored snapshot of an open viewer is reset to the poster on connect — the fresh
  controller holds no render for it.

**THE THUMBNAIL IS TRACESPACE TOO, UNDER NODE, FROM THE SAME BUILD.** `bin/build-tracespace` runs
esbuild twice over ONE pinned `node_modules` — `vendor/javascript/tracespace.js` for the browser,
`tools/gerber-svg/tracespace.mjs` for node — so the tile, the poster and the viewer are one picture
and **there is no second Gerber parser anywhere in this app**. The two artifacts being
byte-identical is a coincidence of the build flags, not a reason to ship one: do not merge the two
outputs. `tools/gerber-svg/render.mjs` takes
`layer <file>` or `board <file>…` and writes SVG on stdout; it is **exec'd as a subprocess exactly
like resvg, pdfium, f3d and stl-thumbnailer**, and nothing links node into Rails.
**`Previews::Gerber` claims every `pcb` extension but `.gbrjob`**, derived from `ROLE_BY_EXT`, never
a second list: a job file names its siblings, and a renderer is handed ONE file's bytes and can reach
no directory, so `.gbrjob` stays the one `pcb` extension with no renderer (`registry_test.rb` pins the
subtraction and the equality with `GERBER_EXTS`).

**`Previews::GerberZip` claims `zip`, and the cost is stated**: every zip gets a preview row and ONE
bounded read (bounded first by the job's 32 MB `MAX_PREVIEW_BYTES`), and a non-Gerber zip terminates
in `unsupported` and is not read again until its content changes. `GerberArchive.listing_from`
decides which members are the board, so the renderer and the zip's file page cannot disagree.
**Members are extracted UNDER THEIR BASENAME into one subdirectory per member, NEVER under the
entry's own path** — entry names are user data and may say `../` (the per-member subdirectory also
lets two folders' `copper_top.gbr` both keep their basename) — and resolved through
**`GerberArchive.entries_by_name`**, never `zip.find_entry`: the listing reports names scrubbed to
UTF-8 while an entry's own name is ASCII-8BIT, so a non-ASCII name misses its member and a good board
answers `unsupported`. Bounded again by `MAX_MEMBERS` (64) and `MAX_EXTRACTED_BYTES` (64 MB), both
refused as `unsupported`.

**THE BYTE BOUND IS TWO CHECKS AND NEEDS BOTH — the declared sizes are the PRE-CHECK, the capped read
is the BOUND.** Summing the central directory's declared sizes before inflating is cheap and catches
the ordinary oversized export, but a declared size is the archive's claim: `Zip::Inflater#read`
(rubyzip 3.6.0) never consults `decompressed_size` (only `PassThruDecompressor`, for STORED entries,
does), so a zip that lies about its sizes inflates without limit. Each member is therefore READ under
a cap against a running total — `read(remaining + 1)`, refused before it is written when it comes
back longer than the budget. Neither check replaces the other.

**BOTH STEPS OF A GERBER RENDER RUN UNDER A WALL-CLOCK LIMIT, AND NO OTHER RENDERER DOES**
(`GERBER_RENDER_TIMEOUT`, default 60 s, for each step; `Previews::Subprocess` kills the process group
and raises the caller's error, `RenderError` from node and `RasterizeError` from resvg). The other
renderers are each handed ONE file the job has already capped; this pipeline's runtime is driven by
decompressed, user-supplied geometry at both steps, and resvg is handed node's OUTPUT, which no cap
measured. So `SvgRasterizer.to_png` takes a `timeout:`, and `Gerber.rasterize`, the one door both
Gerber renderers reach it through, passes the limit. An unbounded render holds a Solid Queue worker,
and the workers serve every queue. Use `popen3` with stdout and stderr drained in their own threads,
never a single-threaded read: a board's SVG is several MB, so one reader deadlocks on the pipe and the
timeout then kills a render that was working. Whether resvg on a maker's own SVG, pdfium, f3d and
stl-thumbnailer get a limit is undecided (open work), pending timings of the largest real files; a
limit that is too tight turns a slow, correct render into a `failed` row.

**THE HAIRLINE STYLESHEET IS NOT APPLIED TO A GERBER, HENCE `SvgRasterizer.to_png`'s `stylesheet:`
KWARG.** `STYLESHEET` pins every stroke to 1.5 device pixels for sources drawn in hairlines (a
LightBurn file, a DXF). A tracespace render carries the aperture's own diameter as its stroke width,
so applying it would paint a 0.5 mm signal trace and a 2 mm power trace as one line, and put a 1.5 px
border around the substrate, mask and drill `<rect>`s. `stylesheet: nil` passes NO `--stylesheet`
flag; the default is unchanged for every other caller. **A layer that plots nothing is
`unsupported`, not `failed`** — an empty `.gbo` is what a board with no bottom silkscreen exports,
resvg refuses its `viewBox="0 0 0 0"`, and `failed` is what `Enqueue` retries (an error badge,
re-rendered forever, on a file nothing is wrong with). `render.mjs` answers exit 4 for it and
`Gerber#run_node` maps that one code.

**`available?` GATES ON NODE AND THE VENDORED BUNDLE**, and a box missing either degrades every Gerber
to `unsupported` — the graceful path `Stl`/`Mesh`/`Pdf` take without their binaries. Both halves are
needed because each can be absent alone (a dev machine before `bin/build-tracespace`; an image without
node). **The CI runner image carries node for the reason it carries resvg** — without it every render
assertion in `gerber_test.rb`/`gerber_zip_test.rb` SKIPS, which is green over nothing.

**"Convert the Gerbers and use the 3D viewer" was refused** — `docs/reference/roads-not-taken.md`
§10. A board export is a 2D artefact, there is no permissively licensed Gerber→mesh pipeline, and
what was wanted was the 3D viewer's *interaction*, which is the shared viewBox module above.

**The S3 caveat is KiCanvas's, unchanged**: stated once, under `:model3d` below.

## `:model3d` is the browser's own viewer, and Online3DViewer is what decides its list

**The engine is ONE vendored bundle and its WebAssembly importers are SEPARATE FILES.**
`bin/build-o3dv` esbuild-bundles `online-3d-viewer@0.18.0`'s `source/engine/main.js` into
`vendor/javascript/o3dv.js` (one importmap pin, `preload: false`, dynamic-imported by
`modelviewer_controller.js` on the click, the KiCanvas/tracespace pattern) and copies the
OpenCascade, rhino3dm and Draco importers into `public/o3dv/<version>/`. **Build from `source/`,
never from the package's own `build/engine/o3dv.module.js`** — that file leaves nine bare imports
unresolved (`three`, five `three/examples/jsm/loaders/*`, `fflate`), so vendoring it resolves `three`
through this app's pin at a different version than the engine's, and needs five new pins nothing else
wants.

**The `three` pins are an ADDON CONTRACT and nothing else.** No file in this repo imports `three`.
`chaim354/tinkerex-addons`' openscad bundle dynamic-imports `three`,
`three/addons/controls/OrbitControls.js` and `three/addons/loaders/3MFLoader.js` through the HOST
importmap (`Tools::AddonsController#merged_importmap`), so removing any of those five pins —
including the transitive `three-core` and `fflate` — breaks that addon at runtime with no local error
pointing at the pin.

**Upstream fetches its wasm importers from jsdelivr, and `bin/build-o3dv` REWRITES those URLs.**
0.18.0 has no setter: `LoadExternalLibrary` injects a `<script src>` at a hard-coded CDN URL and
`CreateOcctWorker` runs a string-patched worker from a `blob:` URL. All are wrong here —
`script-src 'self'` refuses both shapes, a self-hosted box on an isolated network has no jsdelivr,
and §9's vendoring rule is "no CDN". The build patches them to `/o3dv/<version>/`, replaces the blob
worker with a plain same-origin one, and then **refuses to ship a bundle that still contains a
jsdelivr string, or one that does not contain the local paths** — the second half is what catches a
patch that deleted rather than replaced. `test/system/o3dv_test.rb` asserts the same from the
browser: the page requests our worker and nothing from a CDN.

**occt-import-js is LGPL-2.1 and that is fine, on the posture the image already takes for OCCT.** It
is a separate WebAssembly file the browser fetches and runs on its own; nothing links against it and
none of it is copied into our bundle, which is the LGPL's dynamic-use case, and replacing it means
dropping a different build into `public/o3dv/<version>/`. Its licence text, and OpenCASCADE's, ship
beside the wasm. **web-ifc (MPL-2.0) is NOT shipped** and `.ifc` is absent from the viewable list, so
nothing can reach that importer. §9.

**`'wasm-unsafe-eval'` in `script-src` is what keeps the CAD importers working when the policy is
enforced.** Chrome refuses `WebAssembly.instantiate` under a `script-src` carrying neither it nor
`'unsafe-eval'`; it permits no `eval`, no `new Function` and no string timer, so it is not the
widening `'unsafe-eval'` would be.

**THE URL MUST CARRY THE FILENAME — `named_blob_file_path`, never `blob_file_path`.** The engine picks
its importer from the fetched URL's trailing extension (`GetFileExtension`), never from the bytes or
a Content-Type. This is KiCanvas's rule too, with the same silent symptom: the viewer never
recognises the file and the page falls back to the poster with nothing in the console. Both templates
and the model page's `data-url` options use the named route.

**IT BINDS ON TWO URL BUILDERS AND ONE PARTIAL.** `named_blob_file_path` is the maker's;
`Project::Publication#file_url_for(id, filename:)` is a visitor's, whose `filename:` rides the public
route's optional glob for this rule's sake and KiCanvas's (which is also why that route is
`format: false`). Both pages hand the result to `files/viewers/_model3d.html.erb` as the strict local
`named_url:`, so the partial cannot pick a builder: there is ONE place the rule can be broken.

**THE EIGHT VIEWER PARTIALS ARE SHARED BY A SESSION-AUTHED PAGE AND A SESSIONLESS ONE, SO EVERY URL
AND EVERY USER-SCOPED OBJECT ARRIVES AS A STRICT LOCAL** (`app/views/files/viewers/_image _pdf
_kicanvas _gerber _code _model3d _measure _static`, rendered by the maker's `files/_viewer.html.erb`
— which `files/show.html.erb` renders, fed by `FileViewer#viewer_state_for` — and by
`public/files/views/show.html.erb`; the branch that picks one is `FilePreview#preview_kind`, a
CONCERN rather than a shared superclass because the two controllers deliberately have none — §14d).
**No route helper and no `current_user`/`capabilities` call is permitted inside one.** A partial
must not be able to tell which page it is on; that is why one copy can serve both, and why a
maker-only fact (the repo banner, History, Notes, the commit link) stays on `show.html.erb`. Break it
and a PRIVATE route renders in a visitor's DOM with a 200 and nothing red.
`test/architecture_invariants_test.rb`'s Public scan globs this directory and enforces BOTH arms:
the session accessors (`SESSION_ACCESSOR`), and any `*_path`/`*_url` identifier the partial's own
`locals:` line does not declare — read off the partial, so the allowlist cannot drift from the
signature.

**A DERIVED ASSET OF A PUBLIC FILE IS SERVED THROUGH `public_file_preview`, NEVER `url_for(asset)`.**
An Active Storage blob URL (`/rails/active_storage/blobs/redirect/<signed_id>/…`) is
**unauthenticated and never expires** (`ActiveStorage.urls_expire_in` is nil), so a thumbnail lifted
off a public page keeps answering after the project goes private, forever.
`Public::Files::PreviewsController` asks the SAME permission the byte route asks
(`Project::Publication#deliverable!`, and `current_preview` for "current content, current renderer
build") and then redirects to a **service** URL, which carries
`ActiveStorage.service_urls_expire_in` (5 minutes). It needs `include ActiveStorage::SetCurrent` — a
public controller stands on `ActionController::Base` (§14d) and inherits nothing of Active Storage's,
and `blob.url` raises without `Current.url_options`. Do not set a global `urls_expire_in` instead: it
breaks a `loading="lazy"` image scrolled to after the window and still checks nothing about the
project. **Every row with nothing to serve and every unpermitted node is the same 404**, because an
`<img>` cannot use a status and a stranger must not be able to tell the two apart. "Nothing to
serve" is the row's own predicate, by kind: a thumbnail is served while `showable?` (an older
build's picture stays up through its rebuild), the Measure payload only as `current_build?`.

**THE SHARED PARTIALS THEREFORE BUILD NO ASSET URL EITHER.** `files/_thumb.html.erb` (rendered both
privately and under `app/views/public/projects/`) and the four viewer partials that poster a
thumbnail (`_static`, `_model3d`, `_measure`, `_gerber`) take it as a strict local (`url:`,
`thumbnail_url:`), built by the maker's page with `ApplicationHelper#preview_src` (the one private
spelling, nil for any row that is not `showable?`) and by a visitor's with
`Project::Publication#preview_url_for`, which carries `link_params` so an unlisted project's hero
keeps its `k`. **A THIRD ARM of the Public seam guard** refuses `\burl_for\b` AND `\bpreview_src\b`
outside ERB comments in those files and in EVERY PUBLIC TEMPLATE: the second arm matches only the
`_path`/`_url` suffix a route helper carries, so it cannot see `url_for(thumbnail.asset)`, and
`ApplicationHelper` is in a public view context too, so `preview_src` is callable there.
`assert_no_private_urls` (`test/support/public_fixture.rb`) refuses `/rails/active_storage/` in a
public response body beside the private `/files/` URLs — **but only where a suite calls it on a page
with a ready picture** (the preview suite and the file-view suite, which seeds one ready thumbnail
for that reason); the guard arm is the structural fence, those calls the behavioural one. **The
MAKER's own page still emits a blob URL, and that is the decision** — it is session-authed — which
makes this a split rather than a global replacement, pinned in `public_preview_test.rb`.

**Two known gaps, not fixed here.** The OWNER's preview of a **private** project renders dead public
URLs (`file_url_for` names the public route, which 404s while the project is private), thumbnails
included — open work. And an **unknown `kind`** (`/preview/other`) does not 404: the `kind:
/thumbnail|geometry/` constraint keeps it off this action, but `files/:id(/*filename)` one line below
matches with a decorative `filename` and serves the file's own bytes with a 200, behind the same
`deliverable!` — surprising rather than a leak, pinned in both directions by
`public_preview_test.rb`.

**`VIEWABLE_3D_EXTS` AND THE RENDERER REGISTRY ARE TWO LISTS, AND THEY DO NOT MATCH.** The browser
list is the engine's importers minus four stated absences (`ifc` unshipped, `svg` owned by the
Measure branch which returns first, `bim` not a maker format, `brp` a second spelling of `brep`). The
server list is `f3d --list-readers` on the shipped F3D 3.5.0 (`F3D_VERSION` in the `Dockerfile`),
which has no reader for `3dm`, `amf` or
`fcstd` — so those open in the browser and have no thumbnail; registering them would create a
preview row and a job for a render that can only fail. `3mf` is absent from the F3D list because it
already has a better renderer, the slicer's own embedded thumbnail. Both directions are asserted in
`registry_test.rb`.

**A ROLE IS WHERE A FILE FILES, NOT WHETHER IT RENDERS.** The mesh formats are `model`, but `.fcstd`
is viewable and stays `cad_source` (a FreeCAD project you go back and edit; making it `model` would
MOVE it out of `cad/` on the user's NAS) and `.svg` stays `vector`. **A widening's FILING rules reach
existing users ONCE, by a data migration, never by a re-seed on read**
(`db/migrate/20260906140000_rederive_model_roles_and_seed_filing_rules.rb` is the shape):
`FilingRule::Lookup.seed!` stays guarded by `exists?` because the Shelves page promises a removed
rule files into `other`, so the migration tops up only users who already hold rules (a user with
none is seeded in full on first read). Its `down` takes only its own extensions, because the folder
column is free-form and a hand-made rule filing something else into `models` must survive a
rollback. The ROLE half is `FileAttachment.classify_unclassified!`'s job (the third consequence of
the one table, above), so a widening's migration carries the filing top-up alone.

**THE ENGINE NORMALISES UP-AXIS AT IMPORT, SO THE CONTROLLER MUST NOT.** Each importer declares its
format's up direction and `ThreeModelLoader` rotates the object -90° about X wherever that is Z, so
the scene is always Y-up; a per-format camera table would now lay every STL on its side. The trap is
the DIMENSIONS: `Viewer#GetBoundingBox` reads the ROTATED scene and reports a Z-up file's height as
its depth. `OV.GetBoundingBox(model)` walks the imported model's own vertices, through mesh
INSTANCES so an assembly's node transforms apply, and is the only honest source.

**A 3MF's UNITS AND ITS SLICER COLOURS COME FROM THE SERVER'S MANIFEST, NOT FROM THE IMPORTER.**
three.js's `3MFLoader` **ignores `<model unit>`** (a 3MF in metres reads 1000x short), so
`showDims()` multiplies by a factor the server read; and it cannot see a slicer's **filament
colours**, which Bambu Studio and PrusaSlicer keep in their own `Metadata/*.config`.
`ThreeMfManifest` reads both — **one bounded port read, judged on the catalog's `size` column first
and cached in `Rails.cache` by content token with the bytes' nil cached and a port failure never,
`GerberArchive`'s shape exactly** — and `FileViewer#viewer_state_for` / `Models::Page`
(`ModelsController#show`) hand it over as data attributes (per `<option>` on the model page: the
manifest is a fact about one FILE and the switcher swaps files). A file opened in the model page's
pane goes through `files/_viewer`, the file page's own chain, so the manifest reaches the viewer the
same way on both.

**The colours are applied BY THE ENGINE'S MESH INDEX, and three rules keep that safe.** The match is
`userData.originalMeshInstance.id.meshIndex`, never a name — a Bambu `<object>` carries no `name`.
The server answers **one colour per leaf mesh in `<build><item>` order with components resolved
depth-first**, the order the loader builds and the engine numbers; **resource order is not build
order**, and a walk over `<resources>` paints a Bambu project's parts in each other's colours.
Nothing is applied unless the list length **equals `model.MeshCount()` exactly** (a wrong colour on
the wrong part is worse than grey); a mesh carrying its own vertex colours is left alone — the
reachable case is a slicer project whose meshes kept an `m:colorgroup`, NOT a plain CAD export, whose
manifest is all-null and never reaches that guard, so a test of it needs a slicer fixture (no test
pins it yet); and the material is
**cloned first**, because the engine shares one material object across every mesh built from one 3MF
material. **Painting is out of scope** — Bambu `paint_color` and PrusaSlicer
`slic3rpe:mmu_segmentation` are per-triangle assignments the loader drops, and a PrusaSlicer volume
is a triangle range of one mesh, so a Prusa object's colour is its whole mesh's.

**`--ready` MEANS "THE VIEWER IS OPEN", NOT "THE MODEL RENDERED".** `EmbeddedViewer` measures its
parent's `clientWidth`/`clientHeight` in its constructor and `.model-viewer-stage` is `display:none`
until that class lands, so the class must be added BEFORE the engine is constructed or the canvas is
0x0 forever. Success and failure are carried by `data-modelviewer-state` (`loading`/`ready`/
`failed`), which is also what the system test drives. Any error puts the server-rendered thumbnail
poster back.

**THE 3D VIEWER'S LIFECYCLE IS THE BOARD'S, PLUS ONE RULE THE ENGINE ADDS.** Four rules, each driven
by `test/system/o3dv_test.rb`:

- **Connect rests the element**, as the board's does (under `:gerber` above). The clone carries `--ready`, the state and the dims over a blank cloned
  canvas, and the fresh controller has no engine.
- **One staleness token.** `generation` is set in `initialize` and bumped by ✕ Image and by a
  disconnect, and only the latest load may act.
- **The engine is ONE record.** Its callbacks close over that record, never over a controller field.
  `Destroy()` does not stop a running import, so a callback routed through the controller lets a
  released engine's late failure fail the next load.
- **One import per engine.** A load asked for while one runs is silently dropped
  (`ThreeModelLoader.LoadModel`'s `inProgress`), after `LoadModelFromInputFiles` has already thrown
  away the running import's progress element, which wedges the engine until ✕ Image. A source switch
  therefore waits for the running import before asking for the next. "`LoadModelFromUrlList` clears
  the viewer itself" holds only for an IDLE engine.

**One known cost: an orphaned import logs one console error.** Leave the page or press ✕ Image while
a valid file is still importing, and the import finishes on the destroyed engine and logs
"Uncaught DOMException: Failed to execute 'removeChild' on 'Node'". Cosmetic; a failing import does
not reach it. The fix (open work) is a per-engine mount `<div>`, which needs a CSS rule beside the
addon-shared `.model-viewer-stage > div`. A test that trips `assert_no_console_errors` on this
message has met this case.

**THE RESTORE IS PINNED FOR ALL THREE LAUNCHABLE VIEWERS** (the board, this one and the Measure view)
by one helper, `WebHelpers#back_through_turbo_cache`. It proves the page came out of Turbo's cache
before anything is asserted, because a Back that re-fetched the page would pass every "rests at the
poster" assertion against a page that was never open. The Measure view opens a fresh drawing on its
own, so its test holds the geometry poll to see the rest at all.

**BOTH CODE VIEWERS REST TOO.** `codeview_controller.js` and `editor_controller.js` each remove their
fallback `<pre>` in `mount` once CodeMirror is up, so a restored snapshot has no `fallback` target:
without a rest, connect throws "Missing target element", the code area stays blank after Back, and
the editor's Save bar (appended outside CodeMirror) survives wired to nothing. Each `#rest` clears
what is left and puts a fresh fallback back before the load. `code_viewer_test.rb` drives both
through `back_through_turbo_cache`, and the editor's case saves afterwards, so a remounted editor
that is not the live one, or a second Save bar, goes red.

**ON S3 A VIEWER'S FETCH LEAVES THE ORIGIN, AND BOTH HALVES OF LETTING IT ARE STATED ONCE.** The blob
route answers a presigned redirect to the bucket, so the 3D viewer, KiCanvas, the Gerber viewer and
the public bundle all fetch cross-origin. The browser reads that response only if (1) the bucket's
CORS rule allows this app's origin — an operator step Rails cannot perform,
`docs/guides/DEPLOY.md` — and (2) the CSP's `connect-src` names the bucket's origin, which
`config/initializers/content_security_policy.rb` asks the port for per response
(`FileLayer#presigned_origin`: the SDK's resolved endpoint on s3, nil on share and chunk_remote,
which stream from Rails). **Never hand-write a store address into the policy**: a copied literal
keeps naming the old host after the store moves. While the policy is report-only, `connect-src`
blocks nothing; a failing fetch on s3 is the CORS rule or the endpoint. Pinned per leg by
`content_security_policy_test.rb` and, for the port's answer, by the shared adapter contract.

## `:video` is the browser's own player, and a byte range is answered by whoever holds the bytes

`.mp4`, `.m4v` and `.webm` get a `<video controls preload="metadata">` on the file page, the model
pane, an embedded file block and a visitor's page (`files/viewers/_video`, strict `blob_url` local),
read from the byte route like `:image` and `:pdf`.

- **`FileAttachment::INLINE_VIDEO_EXTS` is the BROWSER's list, like `INLINE_IMAGE_EXTS`, not a
  role.** The three keep the `other` role, so nothing files differently or moves on the NAS.
  **`.mov` is deliberately absent**: whether a browser plays one depends on the codec inside (HEVC
  plays in Safari, not in Firefox), so a player there would promise a picture many visitors cannot
  see. It keeps `:other` and the Download button.
- **`FileDelivery::SAFE_INLINE_TYPES` must name every one of those extensions' Marcel types**
  (`video/mp4` covers `.m4v`). `<video>` plays an attachment just as well, so a missing type looks
  fine and is the one video the browser was told to save, and whose S3 URL is signed as an
  attachment. `file_attachment_test.rb` asks Marcel the same question FileDelivery asks.
- **A player needs HTTP Range, and each of the three mechanisms answers it differently.** Safari will
  not play a file whose server answers its `bytes=0-1` with a 200, and every seek is another range.
  **Redirect** (s3) needs nothing: the store answers ranges itself. **SendFile** (share) and
  **Stream** (chunk_remote) go through ONE rule, `FileDelivery#answer_range`: a single satisfiable
  range is a 206 with Content-Range, a range wholly past the end is a 416 with `bytes */size`, and
  everything else (several ranges, a malformed header, an `If-Range` with no validator of ours to
  match, a zero-byte file) is the whole file with a 200, which RFC 9110 permits. `send_file` itself
  answers no ranges at all.
- **`FileDelivery::FileSlice` has NO `to_path`, and must not get one.** Rack::Sendfile accelerates
  only a body that answers `to_path`, and a proxy handed the PATH would send the whole file under our
  206. A range is therefore always served by Rails, while the whole file keeps `send_file` and its
  acceleration (`share_delivery_test.rb` pins both).
- **A Stream answers ranges only if it names `size:` and `slice:` (`FileLayer::Delivery`), and
  chunk_remote's slice fetches ONLY the chunks a range covers** — skipping through the whole-file
  enumerator would pull every earlier chunk through Rails on a seek. Positions are the manifest's
  **lengths summed in seq order**, the same concatenation the whole-file stream emits, **never the
  mirrored `offset` column**, so a range and the whole file cannot disagree about where a byte is. A
  chunk whose bytes are not its recorded length **raises** rather than being sliced, because every
  position after it would be wrong under a Content-Length already sent. The presign stays eager and
  covers the whole manifest, one POST per request: a dead sync server must surface as a 503 before
  the headers go out, never mid-body (`chunk_remote/contract_test.rb` pins the fetch list, the
  journey suite a range across a real chunk boundary).
- **`media-src` is `connect-src`'s lambda, not a copy of it.** A `<video>` follows the blob route's
  302 to the bucket just as the viewers' fetches do, and an absent `media-src` falls back to
  `default-src 'self'`.
- **There is no grid thumbnail for a video, and that is a licence decision, not an omission.**
  Nothing in the image can decode a frame: Debian's `ffmpeg` is built `--enable-gpl` (§9), so no
  renderer is registered, `Registry.for` answers nil, and the grid shows the extension badge
  ("Preview not supported"). On the file page `preload="metadata"` lets a desktop browser show the
  first frame without a poster (iOS Safari draws nothing until Play).

## The workbook viewer: an `.xlsx` is a grid, and a save is operations on its XML

`:spreadsheet` (`files/viewers/_spreadsheet`, `spreadsheet_controller.js`,
`Files::SpreadsheetsController`, `Xlsx`). The file page shows each worksheet as a tab of the values
Excel last stored; a maker edits cells and adds or deletes rows; Save rewrites the same node.

**`spreadsheet` IS ITS OWN ROLE BECAUSE `document` IS A TEXT ROLE.** Every reader of `TEXT_ROLES` —
`preview_kind`'s `:text` branch and the TextThumb registration — would treat a zip as source text. It
files into `docs/` like `document`, sits in `Model::Intake::EXCLUDED_ROLES`, and
`FilePreview::SPREADSHEET_EXTS` is derived from it, so a new workbook extension is a `ROLE_BY_EXT`
line — once `Xlsx` can actually read that format (`xlsm`/`xls`/`ods` cannot be read today).

**EDITED AS OOXML; EVERY PART NO OPERATION REACHED IS COPIED VERBATIM.** Never route a save through a
library that loads the workbook into objects and writes it back: such a writer (rubyXL, for one)
drops markup Excel relies on (`x14ac:dyDescent`, `mc:Ignorable`) and rewrites `styles.xml` after a
one-cell edit. `edit_test.rb` asserts untouched parts byte-for-byte and the edited sheet's other cells
node-for-node, so a re-serialising writer goes red. The two stated exceptions: workbook.xml gains
`fullCalcOnLoad` (nothing here evaluates a formula), and the calcChain goes with its relationship and
content type (it goes stale the moment a formula cell is overwritten, and Excel repairs a stale one).

**A SAVE SENDS OPERATIONS, NEVER THE GRID.** Row inserts and deletes are logged as they happen; cell
values are diffed at Save against what was loaded, through each grid row's original index. A cell
nobody touched is never rewritten, which is what makes a cut sheet (only the first 1,000 rows shown)
safe to edit. **Undo and redo are OFF** (`ignoreHistory = true`): jspreadsheet replays history with
its events suppressed, so an undone insert would leave a logged insert the grid no longer shows.
**Spare rows to type into exist only where the sheet really ends** — past a cut sheet they would be
the file's own hidden rows. `test/system/spreadsheet_test.rb` mutation-checks the log, the diff, the
row identities and the history switch.

**THE PAGE IS IN ONE PHASE, AND THE GRIDS TAKE NOTHING FROM THE MOMENT A SAVE LEAVES UNTIL THE FILE
IS READ BACK** (`PHASES` in the controller: `loading`, `clean`, `dirty`, `saving`, `conflict`). A save
carries the operations gathered when Save was pressed and then rebuilds the grids from the file, so an
edit taken in between would be lost under a status reading "Saved". The lock is jspreadsheet's own two
runtime switches, `editable` and `allowInsertRow` (Enter on the last row adds one without asking the
first), set on every grid, including one first shown mid-save. A save refused as stale stays locked
with Reload on offer, since no retry from that page can succeed; any other refusal goes back to
`dirty`, edits intact. **Do not add a flag beside the phase**: separate flags let the page be saving
while editable, refused with Save lit, and failed with the row buttons lit. The same test file
mutation-checks every cell of the table.

**ROW OPERATIONS ONLY WHERE EVERY ROW-ADDRESSED THING IS ONE `Edit` MOVES**: cells, merges, the
dimension, and every formula in the workbook that points at the sheet (`Xlsx::FormulaRefs`, Excel's
grow/shrink/`#REF!` rules; a shared formula is written out longhand first). Everything else —
conditional formatting, validation, hyperlinks, filters, drawings, comments, tables, page breaks, an
`extLst`, array formulas, a defined name mentioning the sheet, a chart or pivot table anywhere, a
structured or external reference — switches them off for that sheet, with the reason on the page;
cell edits still work. Both lists (`Workbook::ROW_SAFE_PARTS`, `ROW_SAFE_ELEMENTS`) are ALLOWLISTS:
the structure a denylist forgets is the one left pointing at the wrong row. **Widening is teaching
`Edit` to move the thing, then listing it — never listing it alone.** A protected sheet is
read-only; a cell inside an array or data-table formula is locked.

**THE SAVE IS `Node::TextSave`** (git-editing.md, "a fourth door"), and the door checks the token
BEFORE it reads, so a stale save costs no read (pinned).

**BOUNDED TWICE, GerberZip's rule**: the declared sizes are the pre-check (refused before a part is
inflated, pinned) and the capped read the bound; plus the catalog's size before any read, an entry
count, and a whole-workbook cell budget for the payload.

**THE GRID LIBRARY IS INJECTED, AND ITS STYLESHEETS GO IN BEFORE `vendor-overrides.css`.** jsuites and
jspreadsheet are UMD bundles loaded as classic scripts by the controller, once per document; their two
stylesheets are unlayered, so one inserted after the overrides would beat the token skin there
(`.spreadsheet-grid`, both themes — the project Sheets page keeps its light island). They carry
`data-turbo-track="dynamic"` so Turbo drops them on a page without a grid. **A restored snapshot is
rebuilt, never reconnected over** (`back_through_turbo_cache` in the system test).

**A VISITOR'S PAGE SHOWS AN `.xlsx` AS THE DOWNLOAD FALLBACK**: the payload door is session-authed,
and the model page's pane shows the grid read-only (`save: false`).

## Extensionless text is a SEPARATE AXIS, and it must not move files

`File.extname("LICENSE")` is `""`, and so is `File.extname(".gitignore")` — a leading dot with no
second dot is not an extension. **No entry in an extension table can ever reach those files.**
`TEXT_BASENAMES` covers them, matched on the whole downcased basename (`Makefile` and `makefile` both
occur, so downcasing is load-bearing).

`Registry.for_filename` falls back to it; **`Registry.for` deliberately does NOT** — that door takes a
raw extension, and teaching it to also answer for `"LICENSE"` lets a caller holding a genuine
extension match a basename by coincidence.

**It grants no ROLE, and that is the point.** `role_for("LICENSE")` stays `"other"`, so
`Project::Folders` keeps filing it where it files it today. Giving it `document` would MOVE it into
`docs/` on the user's NAS — a change to their files, not to a preview. Same split `.scad` carries:
role answers *where a file lives*, content type answers *how it is shown*.

## A Markdown file page renders, and the source view is one press away

**`.md` and `.markdown` open on a rendered view**: `files/_markdown_view` wraps the file page's viewer
chain in a Rendered / Source toggle (`.view-toggle`, `aria-pressed`; `markdown_view_controller.js`),
Rendered pressed. Five rules:

- **`FileAttachment::MARKDOWN_EXTS` is a DISPLAY subset of the `document` role**, PHOTO_EXTS's shape:
  nothing is added to `ROLE_BY_EXT`, the role stays `document`, and `file_attachment_test.rb` asserts
  each extension is one. `.txt`/`.rst`/`.tex` are prose with nothing to render.
- **ONE PORT READ, OF THE FILE THE PAGE IS ABOUT** (`MarkdownFile`, from `FilesController#show`). The
  source viewer fetches its bytes in the browser, so the rendered view is the only server read, gated
  on the catalog's size at `Readme::READ_LIMIT` (256 KB) before anything is read. It is not a catalog
  pull and touches no metadata in the store, which is what §2/§14a forbid on a GET.
- **THE README PANEL'S RENDERER AND ITS TWO ARMS**, `Readme.render_markdown`: a relative link opens
  the file's page, a picture loads its blob, raw HTML goes through `Markdown`'s one sanitising pass.
  Links resolve against the file's folder and the folders beneath it (breadth-first off the
  Library::Tree the Path row already plucks, `.git` never entered), whose files are ONE capped query —
  constant in the folder's size (`page_query_budget_test.rb`). Past a cap a link is its own text.
- **EVERY FAILURE IS THE SOURCE VIEW**: an over-cap file says "Too large to render; showing the
  source.", an unreachable store says `FilesController::UNREACHABLE` and raises the banner (a
  `Current.library_unreachable` setter), a file gone since the stat says nothing. None shows a toggle.
- **THE SOURCE PANE IS THE SAME CHAIN, MOUNTED HIDDEN**, so an editable `.md` is the editor exactly as
  before (git-editing.md). A Save there makes Rendered stale; the editor's `editor:saved` tells the
  toggle, and pressing Rendered reloads the page. The model page's pane and a visitor's file page keep
  the source view alone.

## An HTML file RUNS — in the sandbox door, never at this app's origin

**`.html` opens on a rendered view too** (spec `docs/superpowers/specs/2026-11-19-embedded-files-design.md`):
`files/_html_view` wraps the chain in the Markdown page's Rendered / Source toggle (same controller),
and Rendered is `files/viewers/_html` — the page itself in a frame served by `SandboxController`
(`GET /sandbox/:token/*path`). Nine rules:

- **NEVER `allow-same-origin`, in the header or on the `<iframe>`.** User HTML at this origin is
  stored XSS — the reason `FileDelivery::SAFE_INLINE_TYPES` refuses `text/html`. The door's ENFORCING
  `Content-Security-Policy: sandbox …` gives the document an OPAQUE origin even when its URL is opened
  in a tab; the frame's `sandbox` attribute is the same string (`HtmlSandbox::PERMISSIONS`). Granting
  that one token hands the page the session and every door. Pinned by `sandbox_test.rb`,
  `file_embed_test.rb` and, in a real browser, `embedded_files_test.rb` (the probe reads
  `parent:blocked cookie:blocked origin:null`); all three go red on the mutation.
- **ENFORCING, NEVER REPORT-ONLY.** Browsers ignore `sandbox` in a report-only policy, and the app's
  own policy is report-only. Rails' CSP middleware skips a response that already carries a policy;
  `content_security_policy false` keeps the app's off the door's 404s and 304s (and its nonce, which
  reads the session).
- **THE TOKEN IS THE CREDENTIAL, NEVER THE SESSION.** An opaque-origin document's requests carry no
  `SameSite=Lax` cookie, so a cookie-checked door serves the page and refuses everything it loads.
  `HtmlSandbox` signs owner + HTML node (+ project, on a visitor's page) under its own purpose,
  URL-safe (a path segment), 12 hours, minted per render. `Referrer-Policy: no-referrer` keeps it off
  the CDNs. The door skips forgery protection: GET only, no session, and Rails' cross-origin-JS check
  would 422 the page's own `<script src="app.js">`.
- **A PATH RESOLVES IN THE HTML FILE'S FOLDER AND BELOW, BY PARENT EDGE AND NAME** — never a
  `storage_path` (chunk_remote has none), never above. An empty, `..` or dot-led segment is REFUSED,
  never normalised; the dot rule is what keeps `.git`, `.trash` and dot-files out.
- **A PUBLIC TOKEN RE-ASKS THE PROJECT ON EVERY REQUEST** — still published, and `permits?` for the
  page AND each file it loads. The case that reaches `resolve`'s own check is an HTML file the project
  holds by ATTACHMENT from outside its folder: the page is public, its neighbours are not.
- **BYTES THROUGH THE PORT'S `read` ON EVERY BACKEND, GATED ON THE CATALOG'S SIZE** (32 MB) before the
  read — a scoped departure from §15: s3's delivery is a redirect, which can carry no sandbox header,
  and a relative URL would resolve against the bucket key. The content token is the ETag.
- **`.html` ONLY, A DISPLAY SUBSET OF `code`** (`HTML_EXTS`, MARKDOWN_EXTS' shape). `.htm` has no
  role, and giving it one MOVES files on the NAS.
- **SOURCE IS THE SAME CHAIN, MOUNTED HIDDEN**, by the same editability rule (`editable_here?`): an
  `.html` outside a working tree is the read-only viewer.
- **ITS TILE IS A DRAWING, NOT ITS SOURCE** (spec
  `docs/superpowers/specs/2026-11-20-html-thumbnail-design.md`). `Previews::HtmlThumb` claims `html`
  over `TextThumb` and draws one picture — an ink browser window, three dots, an orange `</>` —
  whatever the page holds; it never reads the bytes. `TextThumb::EXTENSIONS` subtracts it, or the
  contract test goes red. **Its `THUMBNAIL_REVISION` is never 1, 2 or 3** (it is 4): `TextThumb`
  stamped HTML rows with all three, and a row is current when its revision EQUALS the renderer's, so
  any of them would serve a source picture forever (§14h). Pinned by `thumbnail_map_test.rb` (each
  stamp must turn its row `rebuilding`) and `thumbnail_revision_test.rb`'s BURNED table. It
  rasterises with **`stylesheet: nil`** (Gerber's opt-out: the default pins every stroke to 1.5px and
  makes the window a hairline) and draws `</>` in strokes, never a `<text>` whose face the box picks.

## A File block frames a file's preview area, never a second viewer

A project page's `file` block (`ProjectBlock`, `shared/_file_embed`) shows an HTML file's sandbox
frame directly, and ANY other file as a same-origin `<iframe>` of `/files/:id/embed`
(`Files::EmbedsController#show`; a visitor's: `/u/:handle/:slug/files/:id/embed`) — the file page's
preview area alone in `layouts/embed`. Four rules:

- **THE EMBED IS THE FILE PAGE'S OWN AREA, asked the same way** (`viewer_state_for`,
  `editable_here?`, `MarkdownFile`, `html_frame_url_for`; the visitor's twin is
  `public/files/_viewer`, the chain `public/files/views/show` renders). A block never renders a viewer
  of its own, so a workbook saves and a note edits there exactly as on the page, and the project page
  pays no stat or read per block.
- **`<base target="_top">` AND `data-turbo="false"`** on the embed layout: a link in the frame leaves
  it. Turbo Drive reads an anchor's own `target`, not the base's, and would visit INSIDE the frame.
- **A MISSING FILE ANSWERS IN THE FRAME** (`files/embed_gone`, 404) — the class-level `rescue_from`
  would draw the whole Library inside a block (`Files::InspectorsController`'s rule).
- **THE BLOCK'S NODE FOLLOWS THE IMAGE BLOCK'S RULES**: out of `@page_nodes`, nothing rendered when it
  is not live; on a visitor's page `pub.block_file_node` (live, permitted, not hidden). The editor
  names it by node id, the layout text by `Project::FolderListing#folder_file_paths`' path; a file
  outside the folder is a note on an existing block and an error on a new one, as an image is.

## `/files/thumbnails` MUST answer for a node with no row

`Files::ThumbnailsController#index` must return an entry for every node it is asked about. A missing
key makes `thumbs_controller`'s `if (!entry) continue` leave that cell spinning **and in the poll
set**, so it burns all 40 tries and the spinner stays on screen for as long as the page is open (the
animation is CSS; ending the poll does not end it). Answering at the endpoint fixes every caller at
once — including `projects/_card` and `models/_card`, which hold only a `cover_node_id` and so
*cannot* guard themselves. Do not move the fix back to per-caller workarounds (`files/_list`,
`files/_grid`, `models/_hero_poster` carry them).

**The two no-row cases are different questions and must stay so:**

| cause | answer | why |
|---|---|---|
| nothing will ever render this name, or the node is not live (a tombstone) | `unsupported` | terminal; the client resolves it to a static badge |
| the name IS renderable, the row merely does not exist yet | **omit** | `backfill: false` on this door means a row is genuinely still coming |

Collapsing them trades a hung spinner for a **wrong** one, which is worse because it looks correct.
`thumbs_controller` also resolves stragglers to badges when polling gives up, so "forever" is not
reachable even if the endpoint is wrong.

**`files/_thumb` keeps them apart on a page with no poll, too.** Handed `thumb: nil` it cannot know
which case it is, so a caller that has not already asked the registry passes `name:` and the partial
asks: no renderer draws the terminal badge, a renderer draws the ring. Without it, every published
file with no renderer wears a pending ring nothing will ever resolve. The Library's grid, list and
inspector ask before they render it, and photo callers only ever show images, so they pass no name
(pinned in `public_project_test.rb`).

**NO PUBLIC SURFACE POLLS, BECAUSE THIS ENDPOINT IS SESSION-AUTHED** — so a visitor's poster is
whatever is SHOWABLE at render time (`Preview#showable?`: the current build, or an older build's
picture of this content while it rebuilds), and every public page says so honestly: those thumbs, and
for the rest either `files/_thumb`'s spinner markup standing still or `files/viewers/_static`'s
"Generating preview…", **a statement a reload resolves rather than a promise the page can keep**.
What makes that statement true is the RENDER, not a poll: `Previews::ThumbnailMap.for` backfills on
an anonymous GET (the public project page, and the public file page for its one node). Do not answer a
missing public poster by opening the poll to visitors; the write-on-render is the sanctioned mechanism
and it is bounded per `(node, content token, renderer build)`, plus one re-enqueue per
`Enqueue::STALLED_AFTER` for a row whose job was lost (`Enqueue.needs_job?`, restamped as it heals).

**A SPINNER TURNS ONLY INSIDE A POLL CELL.** components.css keys its animation on
`[data-thumbs-target~="cell"]`, the poll's own markup, so a surface with no cell, public or not, shows
a still ring and needs no rule of its own. Never keep a hand-kept list of non-polling containers
(`test/system/thumb_spinner_test.rb`).

**ONE DELIBERATE ASYMMETRY: `Files::GeometriesController#show` ENQUEUES AND
`Public::Files::GeometriesController` NEVER WRITES.** The visitor's enqueue is at the page render
(`Public::Files::ViewState`, once, through `Enqueue.call(…, retry_failed: false)`), because
`Enqueue.call`'s DEFAULT resets a `failed` row to `pending` and re-enqueues on EVERY call (§14h): on a
door a stranger can issue, an unguarded poll is a doomed render every two seconds for as long as a tab
is open. The flag is load-bearing — dropping it reddens the failed-render reload in
`public_file_view_test.rb`. Do not replace it with a `current_preview` guard: that also skips a row
whose job was lost, so a visitor's Measure view spins with nothing coming. This is `ThumbnailMap`'s
required `backfill:` flag drawn a second time: the render self-heals, the polled door must not write.

**THE MEASURE BAR'S SAVE CONTROLS EXIST ONLY WHERE THERE IS A LIBRARY TO SAVE INTO.**
`files/viewers/_measure.html.erb` takes a required `save:` local; the public page passes **false** and
renders neither the two Save twins NOR the four upload URLs behind them — not a disabled pair, and not
a private write path in a stranger's DOM. Print and Download SVG stay on both pages, being client-side
work over a payload the visitor has already fetched. Absent targets are what
`measure_controller.js#refreshPrintBar`'s `has*Target` guards are for: unguarded, the throw comes out
of `draw()` and Measure is dead on that page, which no integration test can see.

**THE RECIPE PANEL HEADS THE SIDE COLUMN, AND THE VIEWER HAS THE MAIN COLUMN TO ITSELF** (the user's
choice). `files/_lbrn_settings` / `_mage_settings` render first in `.workspace-side`, above `dl.meta`;
beside the preview they squeeze the Measure stage into a small square. `.workspace.has-recipe` widens
the side column to 380px on those pages only. To fit, the units sit in the column headings (Power
keeps its `%` in each cell, being a max / min pair), MillMage's tool is a line under its operation
rather than a column, and a LightBurn file's text strings are a `<details>` that **starts closed**.
`settings_panel_test.rb` pins the order, the closed list and the tool line.

## A file's connections are rows, not a computation

**A FILE'S CONNECTIONS ARE ROWS, NOT A COMPUTATION.** `file_links` holds two kinds — `derived_from`
(from the derived file to its source) and `photo_of` (from the picture to the file it shows) — as
**bare node-id strings with no foreign key**, and **liveness is answered at read time by
`nodes.present`, never by the row**: `FilesController#show` drops a link whose partner is a
tombstone, and `FileAttachment::Reaper` destroys it once that node's undo window closes, from
**either** column. That is deliberately unlike the three lineages this page computes by NAME per
request (`.gbrjob` → its layers, a Gerber zip → its members, a README's links), which stay computed
because they are properties of the bytes rather than statements a maker made. The direction of a link
is decided in `Files::LinksController` from `kind`, never posted, so no door can write one backwards.

## Dot-files are a DISPLAY filter, never a scan skip

`Node.visible_entries(show_hidden)` hides dot-prefixed names; `FilesController#resolve_hidden`
persists the choice in a **cookie**, like `view` and `sort`, because folder links carry only
`folder:` and a param would die on the first navigation. `requested == "1"` is what makes the control
two-way — `?hidden=0` is `present?`, so a `params[:hidden].present?` spelling turns dot-files on and
can never turn them off.

**Never move this to the observer.** The instant a name becomes unobservable, a live node still
pointing there is a ghost the Reconciler can never pair, whose tombstone trips the mass-deletion guard
and refuses that scan **and every scan after it, permanently** (§14b). Hiding a row that still exists,
still syncs and still attaches to projects is trivially reversible.

`.git` is a **separate rule** and stays hidden even with hidden files shown: `Library::RepoMetadata`
keeps the marker indexed as the evidence a directory is a working tree, and on share/s3 nothing
beneath it is observed, so revealing it offers a folder that cannot be opened usefully.

**Build-output directories join the dot-dirs**: `Node.visible_entries` also hides a **directory**
named `node_modules` or `__pycache__` unless hidden files are shown — `Library::BuildOutput` holds the
names, and `Project::FolderListing#hidden_dir?` asks the same question for the walk. Gated on
`show_hidden` like a dot-dir, not unconditional like `.git`, because there is a real reason to open
one (a linker map, a generated header). `build` is deliberately **not** on the list: a lowercase
`build/` is a folder a maker plausibly made themselves, and the project page has no "Show hidden"
control to get it back with. Like every rule in this section it is a display filter only — never an
observer skip and never a write guard — and it hides the **entry**, not its descendants, the same
limit `.git` carries on chunk_remote.

Both scopes go on `Library::Listing`'s `#scope` (`Flat`'s and `InFolder`'s), **not** the `.order`
chain in `#page_rows` — `match_count`/`child_count` read the same object, so on the order chain the
truncation banner and the pager count rows the page never renders.

## Version stacks are a DISPLAY grouping, computed on every read

`Node::VersionStacks` groups a folder's versions, backups and copies of one part into one figure; its
header holds the rule and `version_stacks_test.rb` pins it. The Library's rows and tiles, a project's
Files and folder panels, and Search's Files group draw it. Six things not to undo:

- **Nothing about a stack is stored but a pull-out.** A stack is recomputed from `nodes` on every
  read, so a rename regroups at once and `nodes` gains no column; `StackExclusion` is keyed by
  `node_id` so a pulled-out file stays out through a move (§14b). Never cache a stack on a row.
- **A paged folder pages FIGURES.** `Library::Listing::InFolder` groups the WHOLE folder (`in_folder`,
  two queries), then drops every member but one from the paged query: the one `#page_order` puts
  first (`#stack_anchor`), so the stack stands where its first member would and no page shifts. The
  count, the page count and the OFFSET then all count what the page draws. Grouping one page's rows
  instead splits a stack that straddles a page edge into two.
- **Constant in N, on all three pages** (`page_query_budget_test.rb`'s three stacked probes): the
  members a paged folder left out are ONE query (`Library::Listing#rows_beyond_page`), and every per-row read
  (stat_all, thumbnails, notes, addon origins) is asked about the page's rows and those members in the
  same one call. The project page groups the listing's rows in memory and asks one query for the
  pull-outs (`Node::VersionStacks.for_records`); Search's Files group is five queries.
- **A stack opens in place.** Its row's name or its figure is a BUTTON (`stack_controller.js`), never
  a link and never a selection item: its members are drawn, hidden, beside it, each the row or card a
  file standing alone would be, so Details, the file menu, the poll and the row actions keep working
  on them. Don't make the stack itself selectable: it is not a file.
- **Whether a listing stacks is a SETTING, never a switch on the page.** The account's default is
  `users.stack_versions` (NOT NULL, default true, so no account-creation door sets it), written by
  Settings (`SettingsController#update`) and read directly by the Library and Search. A project's own
  choice is `projects.stack_versions`, NULLABLE: NULL follows the account, and the Edit page's "Use my
  default" posts blank to mean it. `Project#stacking?` resolves the two — never `stack_versions?`,
  ActiveRecord's query method, which reads NULL as false — and a panel asks only `Layout#stacked?`, so
  no panel reads either column. There is no per-panel switch, `panels` key, checkbox or cookie: a
  stored per-panel key is ignored and dropped by the next layout write, and `?stacks=` is inert. A
  switch on one page would be two answers to one question.
- **A backup that stacks leaves the Backups group.** The project page diverts LightBurn and MillMage
  rescue copies into the Files panel's Backups group; in a stacking panel a backup that stacks with a
  file beside it is drawn in that stack instead, and one that stacks with nothing stays in Backups
  (`ProjectsController#load_version_stacks`). A file draws once.

## The inspector is ONE node's frame, and it must stay that

`Files::InspectorsController#show` is the Library's right-hand panel for one selected file: a Turbo
Frame body rendered **without the layout**, built from `files/_meta` and `files/_attach` — the SAME
partials the file page renders, so the two cannot drift. Six rules:

- **Constant in N.** It reads one node, its stat, its current thumbnail, its attach choices, a note
  COUNT, its addon origin and its library path. `page_query_budget_test.rb` asserts it does not grow
  with the file's notes or projects. A per-row query here is paid on every selection.
- **`current_thumbnail`, never `Enqueue.call`.** The panel is opened again and again; `call` resets a
  `failed` render (the asymmetry above), so a direct call would re-queue a broken render on every
  click. `inspector_test.rb` seeds a `failed` row and asserts nothing is queued.
- **Swap mode, never reload mode.** Its `thumbs` controller carries no `reload` value. A reload-mode
  controller here would reload the WHOLE Files page when the render lands; the file page's preview row
  is the one surface that owns reload mode.
- **`target="_top"`.** Open, a project link and every form's redirect replace the Library, never just
  the panel. The Files page's own `turbo_frame_tag` carries it (Turbo does not copy the response
  frame's target onto the page's frame).
- **A missing node answers a frame, never the controller's redirect.** `rescue_from` sends HTML to
  `files_path`, which inside a frame loads the whole Library into the panel. A folder, a tombstone,
  another user's node, a bogus id and a node that vanishes between lookup and `stat` all answer
  `files/inspector_gone` with 404. **Never fold `FetchError` into that rescue**: an unmounted share is
  "couldn't reach", not "gone" (§14a), so if an adapter's `stat` ever starts raising it, it gets its
  own frame with a 503. No adapter's `stat` raises it today (it is a database read of the node).
- **The tiles stay links.** A click opens the file and a double-click opens it in a new tab
  (`fileopen_controller.js`); the panel opens from the file menu's Details (`filemenu:details` →
  `selection_controller.js#details`), from a `?selected=` page, or from the visible Details action
  every list row and grid card carries (`FilesController#details_path_for`, a helper method: a plain
  link to this listing with `selected=` and the page, so it works without JavaScript; with it,
  `data-action="selection#details"` opens the panel in place). Every tile keeps `href=file_path`,
  which a single click, the file menu's Open, a modifier click, Enter and no-JavaScript all rely on.
  - **The model strip above a model folder's files (`files/_model_strip`) is not a selection item**:
    a model is not a file in the listing, so nothing in it goes through `with_selection` and it never
    opens this frame (`model_strip_test.rb` asserts no `data-selection-target` inside it).
  - **Recent and the project hub have no inspector, so their file tiles are never selection items**:
    neither page mounts a `selection` controller. **Their tiles and list rows link `file_path` and
    open the file on a click, and in a new tab on a double-click** (the owner's choice); do not route
    them back through the Library. Their file menu's Details is the one door there: nothing on those
    pages cancels `filemenu:details`, so the entry follows `file_menu_data`'s `details_url`, the
    file's own folder with `?selected=` (a root file's carries no folder).
  - **Every link to a file page on a signed-in page opts in through `FilesHelper#file_open_data`** —
    tiles, list names, photos, the hero, an image block, BOM part names, search results, the
    connections panel, the repo browser (`lib/file_chooser.js`) — **except rendered Markdown (a README
    card, a text block, a Markdown file's own Rendered view) and a `.btn` action**, and that is the
    whole exclusion list. `template_hygiene_test.rb`'s fileopen sweep goes red on any other file-page
    link in `pages` that lacks it; never widen its two exclusions. It reads server HTML, so the repo
    browser's JS-built rows are pinned in `repo_browser_test.rb`.
  - **A browsed row's right-click menu rides the listing.** The server renders no cell there, so
    `GET /library/children?menu=1` hands each entry `file_menu_data` or `folder_menu_data`
    (`LibraryChildrenController#row_menus`), spelled as attribute names with every nil dropped, and
    `lib/file_chooser.js#wire` sets each pair on the row. Three things not to undo: the payload is the
    helper's, never a second hash written in the controller or a URL assembled in the module; `action`
    is appended to the row's own, never written over it, or a click stops opening the file; and only
    browse mode asks, so the chooser's picking modes still get three keys per entry.

**`PHOTO_EXTS` is a DISPLAY subset of the image role, not a second vocabulary.** `jpg jpeg heic heif`
— what a camera writes — get `.thumb.photo` (cropped to fill, on `--photo-stage`); PNG, GIF, WebP,
BMP and TIFF keep `contain`, being more often screenshots, renders and scans. The ROLE stays `image`
for all ten (`ROLE_BY_EXT`), and `file_attachment_test.rb` asserts `PHOTO_EXTS` is a subset of
`IMAGE_EXTS`, so adding an extension still happens in `ROLE_BY_EXT` alone.
