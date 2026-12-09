Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  # Where the browser POSTs CSP violations. NAMED, because the policy's `report_uri` is built from
  # this route rather than repeating the path as a literal — the same reasoning as the Active
  # Storage shadow below: a path written twice is a path that can desync, and a report-uri pointing
  # at a 404 fails SILENTLY. The browser simply stops reporting, and a report-only policy with
  # nothing arriving looks exactly like a policy with no violations.
  post "csp-violation-report" => "csp_reports#create", as: :csp_violation_report

  # Active Storage's direct-upload endpoint, REMOVED. ActiveStorage::DirectUploadsController
  # descends from ActiveStorage::BaseController — not this app's ApplicationController — so it
  # shipped live and UNAUTHENTICATED: an anonymous POST minted a real Blob and returned a signed
  # upload URL. That is an anonymous write surface into storage through Rails (CLAUDE.md §15).
  #
  # REMOVED rather than authenticated: `direct_upload` appears nowhere in app/, config/ or lib/, and
  # both Lexxy editors run attachments-off, so nothing in this app calls it. Re-enabling it should
  # be a deliberate act.
  #
  # DRAWN HERE, NOT VIA draw_routes = false: Preview uses has_one_attached :asset served with
  # url_for, so the blob routes must survive. An app-drawn route DOES win over the engine's — this
  # was verified by driving a real request, because `recognize_path` reports the engine's route for
  # a proc endpoint (it carries no controller/action) and is the wrong instrument for the check.
  #
  # THE PATH MUST BE DERIVED, NEVER A LITERAL. The engine wraps its own direct_uploads route (and
  # every other Active Storage route) in `scope ActiveStorage.routes_prefix` (activestorage's own
  # config/routes.rb), not a hard-coded "/rails/active_storage" — that's only the DEFAULT. Reconfigure
  # config.active_storage.routes_prefix and a literal shadow here silently guards nothing: the old
  # path 404s (nothing left to hit), the engine's route reappears live at the NEW prefix, and an
  # anonymous POST there mints a real Blob again — the original hole, reopened by a one-line config
  # change nobody would think to connect to this file. `ActiveStorage.routes_prefix` is assigned by
  # the engine's own `active_storage.configs` initializer, which runs during app boot strictly before
  # routes are ever drawn or reloaded — so reading it here, at draw time, is safe.
  #
  # `bin/rails routes` still lists the engine's own direct_uploads entry further down the table
  # (routes are tried in declaration order, and ours is declared first) — that is expected and
  # correct. It is SHADOWED, not removed from the table; an auditor grepping the route list will
  # still see it and should not read its presence there as the hole being open.
  post "#{ActiveStorage.routes_prefix}/direct_uploads", to: proc { |_env|
    [ 404, { "content-type" => "text/plain" }, [ "Not Found" ] ]
  }

# --- An HTML file from the library, served to RUN (2026-11-19, embedded files) ---
# SandboxController: a signed token instead of the session, an enforcing CSP `sandbox` policy on every
# response, and `*path` resolved inside the HTML file's own folder (HtmlSandbox). `format:
# false` so `app.min.js` is a path, never a `js` format sliced off `app.min`.
get "sandbox/:token/*path", to: "sandbox#show", as: :sandbox, format: false

# --- Web UI (server-rendered file browser) ---
# THE FRONT DOOR HAS THREE ANSWERS (the landing's second pass, 2026-10-16). Signed out on the public
# demo's box (Tinkerex::Landing.enabled?, which is demo mode), `/` is the marketing landing
# (LandingsController). Signed out anywhere else it is the plain sign-in card -- a self-hosted box has
# nobody to pitch to. Signed in, `/` is Recent. `unauthenticated` is Devise's REQUEST-TIME constraint
# (Warden reads the session and the remember cookie, the question `user_signed_in?` asks); the
# landing's own constraint is read per request too, never at boot, because a test flips
# DEMO_ACCOUNT_EMAIL between requests (Tinkerex::Demo's rule). DECLARED IN THIS ORDER BECAUSE ROUTES
# MATCH IN DECLARATION ORDER: the landing first, or the card answers every visitor; both before
# `root`, or a visitor is redirected to /users/sign_in (landing_test.rb). `root` keeps its name, so
# every `root_path` still means "/" and Devise lands a sign-in and a sign-out there. `devise_scope`
# sets the mapping the sessions controller needs; the landing needs none. THE LANDING'S CONSTRAINT IS A
# NESTED `constraints` BLOCK, NEVER A `constraints:` OPTION ON ITS `root`: a callable route-level
# constraint REPLACES the enclosing scope's rather than joining it (ActionDispatch's Mapping#blocks), so
# that spelling silently drops `unauthenticated` and sends a signed-in user to LandingsController, whose
# Base-controller layout then 500s -- measured, landing_test.rb's "signed in, / is Recent" errored on it.
# Nested blocks accumulate.
unauthenticated(:user) do
  constraints(->(_request) { Tinkerex::Landing.enabled? }) { root to: "landings#show", as: :landing_root }
end
devise_scope(:user) { unauthenticated(:user) { root to: "users/sessions#new", as: :unauthenticated_root } }
root to: "home#index"

  # --- Human-identity web auth (Devise) ---
  # Governs the server-rendered web UI only. The v1 device-token machinery (namespace :v1
  # below) is unchanged. Custom controllers keep our redirect copy + OmniAuth seam.
  devise_for :users,
             controllers: {
               sessions:           "users/sessions",
               registrations:      "users/registrations",
               confirmations:      "users/confirmations",
               passwords:          "users/passwords",
               omniauth_callbacks: "users/omniauth_callbacks"
             }
  # The public demo's one click (Tinkerex::Demo). Inside `devise_scope` because DemoSessionsController
  # is a Devise controller and `sign_in` needs the :user mapping; drawn everywhere, 404 without a demo.
  devise_scope(:user) { post "demo", to: "demo_sessions#create", as: :demo_session }

  # Trash / undelete: list tombstoned nodes + restore (re-points at the kept version).
  resources :trash, only: %i[index] do
    member { post "restore", to: "trash/restores#create" }
  end

  # File library: list / view / upload / download / edit / delete. TWO upload routes, because there are
  # two flows and each deployment has exactly one: `create` takes the bytes for a share/s3
  # library (nothing to presign), begin+finalize is the chunk store's two-phase presigned flow.
  # FilesController gates each on a capability, so the wrong one for this deployment answers 501.
  # `update` is the editor's Save. PATCH rather than POST because it replaces the content of a
  # file that already exists — and `replace: true` REUSES the node, which is what keeps every
  # attachment, BOM link and tag pointing at it (§14a).
  #
  # THE 3D MODELS VIEW (structural redesign §5.4, slice 5): the old /models index as a Library view.
  # Its own path, NOT ?view=models: `view` is the list/grid toggle and lives in a cookie, so a
  # "models" value would be saved and every plain folder link would render this view. DECLARED BEFORE
  # `resources :files`, or /files/models matches files#show id=models.
  get "files/models", to: "files/models#index", as: :files_models
  # THE LASER, CNC AND DESIGN PLACES (2026-12-08, Files::PlacesController): /files/laser, /files/cnc,
  # /files/design. Declared before `resources :files` for the same reason, and CONSTRAINED to the
  # places' keys, derived rather than listed, so no other word is taken from files#show's namespace.
  get "files/:place", to: "files/places#index", as: :files_place,
                      constraints: { place: Regexp.union(Library::Places::KEYS) }
  resources :files, only: %i[index create show update destroy] do
    collection do
      # The two-phase presigned upload (chunk_remote), Files::UploadsController#create and #update.
      post "begin_upload",    to: "files/uploads#create"
      post "finalize_upload", to: "files/uploads#update"
      # On-demand reconcile for a scannable (share/s3) library — index changes made directly on
      # the NAS/bucket now, instead of waiting for the 15-minute recurring Library::ScanJob.
      # Gated on the `scannable` capability in Files::ScansController (chunk mode refuses).
      post "rescan", to: "files/scans#create"
      # Current-version thumbnail state for a batch of node ids (JSON), for the grid's
      # poll-until-ready. Session-authed web endpoint, not the device-token v1 previews API.
      get "thumbnails", to: "files/thumbnails#index"
      # "Has a library scan finished since the page I am looking at was rendered?" (stage 4, S4-3).
      # JSON, polled by scanreload_controller.js after a Rescan, which is what replaced a fixed
      # 6-second guess at how long a NAS walk takes. Session-authed web endpoint like the thumbnails
      # poll beside it, not the device-token v1 API.
      get "scan_status", to: "files/scans#show"
    end
    member do
      get "blob", to: "files/blobs#show"
      # THE FILE PAGE'S PREVIEW AREA ALONE, IN A BARE LAYOUT (2026-11-19, embedded files): what a
      # project page's File block frames. The same viewer, toggles and editor #show renders, no chrome.
      get "embed", to: "files/embeds#show"
      # KiCanvas (stage 3, S3-2) identifies a schematic/board by the URL it fetches, NOT by the
      # bytes it receives: its FetchFileSystem takes the FETCHED URL'S OWN trailing extension as
      # the file's name, so pointed at the plain `blob` route above — no extension anywhere in the
      # path — it never recognises the file as a `.kicad_sch`/`.kicad_pcb` at all and logs "No
      # vaild root schematic was found." regardless of what the bytes actually are (measured
      # against the vendored module). Same node, same auth, same Files::BlobsController#show; `:filename` is
      # NEVER looked up, only ITS OWN trailing extension is read by the client fetching this URL.
      # `format: false` for the reason the identical `tools_addon_asset` route below states: Rails
      # would otherwise slice ".kicad_sch" off as a format segment.
      get "blob/*filename", to: "files/blobs#show", as: :named_blob, format: false
      # The .lbrn2 Measure view's coordinate payload. A SECOND preview kind for the same node
      # (kind: "geometry"), so this neither replaces nor disturbs the thumbnail. The payload
      # itself leaves via the blob URL, off Rails — this action only reports where it is.
      get "geometry", to: "files/geometries#show"
      # The Library's right-hand panel for one selected file (structural redesign slice 3): a
      # Turbo Frame body rendered without the layout, loaded into the `inspector` frame on the
      # Files page. Session-authed like every route here, never the v1 API.
      get "inspector", to: "files/inspectors#show"
      # History is FETCHED, not rendered inline: a cold capped walk is ~100ms and a deep one is
      # seconds, and the file page must not wait on either (tinkerex#178, spec part 3 rule 2).
      # JSON, for history_controller.js.
      get "history", to: "files/histories#show"
      # One commit's bytes for this file, and a restore of them. THE `oid` CONSTRAINT IS PART OF
      # THE SURFACE, not decoration: it keeps `/files/:id/history/:oid` from swallowing any other
      # two-segment path under `history/`, and it means a junk oid is a 404 from the router rather
      # than a lookup this app has to describe. Note it also binds URL GENERATION — a view building
      # one of these with a placeholder must use a hex-shaped placeholder or `url_for` raises.
      get  "history/:oid", to: "files/revisions#show", as: :history_blob,
           constraints: { oid: /[0-9a-f]{7,40}/ }
      post "restore/:oid",  to: "files/restores#create", as: :restore,
           constraints: { oid: /[0-9a-f]{7,40}/ }
      patch "rename", to: "files/renames#update"
      patch "move",   to: "files/moves#update"
    end
    # AN .xlsx's GRID AND ITS SAVE (2026-10-21): GET the workbook as JSON, PATCH a list of edits back
    # to the same file. /files/:file_id/spreadsheet, Files::SpreadsheetsController.
    resource :spreadsheet, only: %i[show update], module: :files
  end

  # --- A text file made from nothing (2026-09-10) ---
  #
  # A DOOR OF ITS OWN, not a parameter on FilesController#create. That action’s job is bytes off a
  # multipart form and it already carries a batch branch; a create-that-takes-no-bytes riding it
  # would need a third arm with its own refusals. Namespaced under files/ so the two stay visibly
  # related without sharing an action -- the shape Files::LinksController already has.
  #
  # THREE SEGMENTS, WHICH IS WHY THIS SITS AFTER `resources :files` AND STILL RESOLVES. The member
  # routes above are all NAMED (`blob`, `geometry`, `inspector`, `history`, `restore/:oid`), so
  # `/files/text_files/new` matches none of them, and the collection ones are two segments long. A
  # member route spelled `:id/:action` would swallow this; there is not one, and adding one would.
  namespace :files do
    resources :text_files, only: %i[new create]
    # A MODEL ZIP UNPACKED BY THE TOP BAR'S UPLOAD (2026-10-21; docs/superpowers/specs/
    # 2026-10-20-zip-upload-unpacks-models-design.md). The browser unzips and uploads each entry
    # through the ordinary doors; these two only make the folders and nudge the catalog, so no zip
    # byte reaches Rails (§15). Two segments, POST only — nothing in `resources :files` matches them.
    post "unpack_folder", to: "unpacks#create", as: :unpack_folder
    post "unpacked",      to: "unpacked_folders#create", as: :unpacked
  end

  # --- Review and commit, for a repository the maker brought (session-authed; never the v1 API,
  # which is device-token only — §14d). Keyed by the repository ROOT node id, because eligibility
  # is "inside a working tree" and has nothing to do with projects.
  #
  # `head_blob` ships HEAD's bytes for ONE path so the browser can diff them against the working
  # tree it already fetches from /files/:id/blob. The server ships two blobs and diffs neither.
  get  "repos/:root_id/commit",    to: "repo_commits#show",      as: :repo_commit
  post "repos/:root_id/commit",    to: "repo_commits#create"
  get  "repos/:root_id/head_blob", to: "repo_head_blobs#show",   as: :repo_head_blob

  # The repository-wide history list. Reached from the file page's own repository panel — a new
  # page with no door is the defect PR #282 fixed (the commit box shipped linked from nowhere and
  # a person found it, not the suite), and it is too recent to repeat.
  get  "repos/:root_id/history",   to: "repo_histories#show",     as: :repo_history

  # --- Library browse (session-authed JSON; data source for the reusable folder/file chooser) ---
  get  "library/children", to: "library_children#index", as: :library_children
  post "library/folders",  to: "library_folders#create", as: :library_folders

  # --- Per-file notes (keyed by node_id, session auth) ---
  post "files/:node_id/notes", to: "notes#create", as: :file_notes
  resources :notes, only: %i[destroy]

  # --- Per-file links (stage 4, S4-8; keyed by node_id, session auth) ---
  # THE SAME SHAPE THE NOTES ROUTES ABOVE TAKE, for the same reason: the subject of a create is a
  # node_id, which is a string the library owns, while the subject of a destroy is a row id.
  post "files/:node_id/links", to: "files/links#create", as: :file_links
  resources :file_links, only: %i[destroy], controller: "files/links"

  # --- A file's preview chosen in the 3D viewer (2026-10-20; keyed by node_id, session auth) ---
  # The node_id shape of the notes and links routes above. POST takes the viewer's PNG; DELETE
  # hands the thumbnail back to the server renderer (Files::PreviewsController).
  post   "files/:node_id/preview", to: "files/previews#create",  as: :file_preview
  delete "files/:node_id/preview", to: "files/previews#destroy"

  # --- Pull a file out of its version stack, and put it back (Shop manual spec §9; keyed by node_id,
  # session auth). The node_id shape of the three above: POST pulls out, DELETE puts back
  # (Files::StackExclusionsController, over StackExclusion).
  post   "files/:node_id/stack_exclusion", to: "files/stack_exclusions#create", as: :file_stack_exclusion
  delete "files/:node_id/stack_exclusion", to: "files/stack_exclusions#destroy"

  # Sidebar places (structural redesign spec §4.1). `:id` IS THE FOLDER'S node_id, not the row's,
  # so the Unpin button names the folder it unpins and a stale row id can never unpin the wrong one.
  resources :pins, only: %i[create destroy]

  # --- Maker: Projects (server-rendered web UI, session auth) ---
  # The maker product hub. Uses * models directly (NOT the device-token /v1 API).
  resources :projects do
    # Return an archived project to the live list. A member PATCH rather than an update to a
    # `status` field: the web form no longer exposes status at all (spec decision #1).
    patch :unarchive, on: :member, to: "projects/archives#destroy"
    # ADOPT IN PLACE (stage 4, S4-6; spec decision D1). A folder ANYWHERE in the library becomes a
    # project without moving: the row's folder_node_id simply points there. A COLLECTION route
    # because there is no project yet — the FOLDER is the subject, and it rides as params[:node_id].
    #
    # Under `projects/` so ShellHelper::SECTIONS lights the Projects rail item off
    # controller_path's first segment (design-system rule 8) with no map edit. It is a POST and
    # always redirects, so the rail is never actually rendered for it — stated so the next reader
    # does not go looking for a missing SECTIONS entry.
    post :adopt, on: :collection, to: "projects/adoptions#create"
    # THE OWNER'S PREVIEW OF THEIR PUBLIC PAGE (stage 4, S4-4; story 5.1). A member GET under
    # projects/, not a door into Public:: — spec §7: `Public::` never reads the session, so the
    # preview is a session-authed route in the private namespace that renders the public partials
    # with a banner, never a bypass in Public::BaseController. `controller_path` is
    # "projects/previews", so ShellHelper::SECTIONS needs no entry and the rail still lights Projects.
    get :preview, on: :member, to: "projects/previews#show"
    # THE EDIT AREA'S PUBLISHING TAB (2026-10-26; spec 2026-10-26-project-edit-area §3): what the
    # Publish panel held, on a page of its own beside Details (`edit`) and Page layout (`layout`). A
    # member GET under projects/ for `preview`'s reason: `controller_path` is "projects/publishings",
    # so the rail lights Projects with no ShellHelper::SECTIONS entry. Its form posts to #update.
    get :publishing, on: :member, to: "projects/publishings#show"
    resources :attachments, only: %i[new create destroy], module: :projects, shallow: true do
      # Finish an attach whose auto-move hit a name collision: move the file in under a new name.
      # SCOPED TO THE PROJECT, and still its own door now that general ones exist: this one can only
      # ever move a file into the named project's own folder, which is the whole of the conflict
      # prompt's job. The general doors are the files member routes PATCH /files/:id/rename and
      # PATCH /files/:id/move (F) — both Node::Move and both FILE-ONLY: a folder is refused
      # until Share#move rewrites a subtree's paths, FileRenaming::FOLDERS_NOT_YET says why.
      # `on: :collection` keeps it nested despite `shallow: true`.
      post :relocate, on: :collection, to: "attachment_relocations#create"
    end
    # THE ADD-MODEL PICKER (2026-10-21, attach-a-model spec): the project page's Models panel opens
    # it. `new` only — the attach itself is POST /models/:model_id/projects, one door for both ends.
    resources :models, only: %i[new], module: :projects
    resources :build_log_entries, only: %i[create destroy], module: :projects, shallow: true
    resources :tasks, only: %i[create update destroy], module: :projects, shallow: true
    # THE BILL OF MATERIALS (stage 2, S2-4). ONE bom per project on the web -- the latest revision,
    # created lazily by the first line's POST and never by a GET. Lines are shallow like tasks;
    # `consume` posts a `consumed` transaction against the project through
    # InventoryTransaction.apply!, the ledger's one door.
    # THE WIRING TABLE (stage 3, S3-3): connections between two labelled ends, with a wire and a
    # note, in order. Shallow like tasks; edited inline on the project page, rendered read-only
    # on the public page later (S3-4).
    resources :connections, only: %i[create update destroy], module: :projects, shallow: true
    # RELEASES (stage 3, S3-5): a snapshot of what the folder held, with a changelog. Create is
    # nested under the project; destroy is shallow, like tasks and connections. There is no update
    # -- a release is a record of a moment, so it is deleted and remade rather than edited, and no
    # `show` because both panels render inline (spec S3-5).
    resources :releases, only: %i[create destroy], module: :projects, shallow: true
    resource :bom, only: :show, module: :projects
    resources :bom_lines, only: %i[create destroy], module: :projects, shallow: true do
      post :consume, on: :member, to: "bom_line_consumptions#create"
    end
    # Free-form spreadsheets. Shallow like tasks and build-log entries: create is nested under the
    # project, the grid page and its autosave/CSV live at /sheets/:id.
    resources :sheets, only: %i[create show update destroy], module: :projects, shallow: true
    # "Look at my library NOW" — the per-project scan button. SINGULAR: there is no scan record
    # and nothing to identify, only a verb. It is nested rather than shallow because the project is
    # what the redirect and the flash are about, and the door files nothing on a scannable backend
    # (docs/invariants/project-intake.md), so the project is context, not a target.
    resource :scan, only: :create, module: :projects
    # THE PAGE'S LAYOUT (stage 4, S4-7; story 6.5; the page editor 2026-09-09, spec
    # docs/superpowers/specs/2026-09-09-page-editor-design.md). SINGULAR: one layout per project.
    # PATCH writes it — `view[<key>]` is the inline toggle, `layout=<draft JSON>` is the editor's
    # Save — and DELETE resets it by REMOVING the override, never by writing the current preset
    # into the row. `controller_path` is "projects/panels", so ShellHelper::SECTIONS needs no entry.
    resource :panels, only: %i[update destroy], module: :projects
    # THE EDITOR IS THE PAGE. `layout` renders projects#show in EDIT MODE — the same action, the
    # same loads, one flag from these defaults — so page_query_budget_test.rb pins both renders with
    # one budget. `layout/panel` renders ONE panel's body for a view the draft has chosen but not
    # saved, through the same action for the same reason: the Files panel reads a dozen ivars
    # #show loads, and nothing else can render it honestly.
    get :layout, on: :member, to: "projects#show", defaults: { editing: "1" }, as: :edit_layout
    get "layout/panel", on: :member, to: "projects#show", defaults: { editing: "1" }, as: :layout_panel
    # THE DRAWER'S TWO CONVERSIONS, read-only and owner-scoped: draft in, YAML out; YAML in, draft
    # with notes and errors out. Neither writes; Save is the panels door above.
    resource :layout, only: [], module: :projects do
      post :yaml, to: "layout_texts#create"
      post :parse, to: "layout_drafts#create"
      # THE TEXT BLOCK'S PREVIEW (content blocks): Markdown in, sanitised HTML out, read-only.
      post :preview, to: "block_previews#create"
    end
    # THE README, AS A DOOR RATHER THAN A FILE (stage 4, S4-4; spec §2 D3). SINGULAR: a project has
    # one README and the door takes NO node id — it resolves the row from the project's own listing
    # (Readme.row_in), which is what confines the git-editing exception to documentation
    # (docs/invariants/git-editing.md). `update` only: creating README.md is still an update to
    # "the project's README", and deleting one is the Files page's delete like any other file.
    resource :readme, only: :update, module: :projects
    # A NEW UNLISTED LINK (stage 4, S4-4; story 5.8). SINGULAR and create-only: there is one token,
    # rotating it is a verb with no id, and there is nothing to GET — the link is on the project
    # page. `mint_unlisted_token` only ever FILLED a nil column, so until now a link handed out
    # once worked forever with no way to withdraw it.
    resource :unlisted_token, only: :create, module: :projects
  end

  # NON-NESTED ATTACH. The file page attaches via a <select> of projects, and a <select> cannot
  # set its form's action — the nested route needs the project in the PATH. Rather than add JS to
  # rewrite `action` on change, the project rides as a body param here.
  # Projects::AttachmentsController#set_project reads params[:project_id], which resolves a body
  # param and a path segment identically, so this reaches the SAME action with no controller
  # change and no second create path. (`attachments_path` is free: the shallow `resources
  # :attachments` under :projects claims only project_attachments_path and the singular
  # attachment_path.)
  post "attachments", to: "projects/attachments#create", as: :attachments

  # Inline photo upload on a build-log entry (share/s3 multipart write). Chunk mode uploads via
  # /files/{begin,finalize}_upload, then POSTs the node_id to entry_photos below. This is
  # Projects::UploadsController's only route: the project-level one went in F-S21-1 (2026-10-19),
  # because the top bar uploads into a project's folder through FilesController.
  resources :build_log_entries, only: [], module: :projects do
    resources :uploads, only: :create
  end

  # A build-log entry's inline photos (attach an existing image node to the entry). Explicit
  # routes so the helpers read entry_photos_path / entry_photo_path (a nested `resources :photos`
  # would generate build_log_entry_photos_path, which the controller/views/tests do NOT use).
  post   "build_log_entries/:build_log_entry_id/photos",
         to: "projects/entry_photos#create", as: :entry_photos
  delete "entry_photos/:id", to: "projects/entry_photos#destroy", as: :entry_photo

  # --- PUBLISHING (stage 3, S3-4). SESSIONLESS: every controller here stands on
  # Public::BaseController < ActionController::Base, never ApplicationController (the seam guard in
  # test/architecture_invariants_test.rb and CLAUDE.md §14d say why). `k` is an unlisted project's
  # token, carried as a query param by every link the page renders (Project::Publication#link_params).
  # `format: false` on the file route: KiCanvas keys on the URL's extension, so the optional
  # `*filename` glob carries the real name and `.kicad_sch` must not be parsed as a format. ---
  scope module: :public, as: :public do
    get "explore",                                to: "explore#index",  as: :explore
    # THE COMPOSE GENERATOR (2026-10-21): a visitor's docker-compose.yml, built in the browser from the
    # repo's own file. GET only, and nothing it shows is posted anywhere -- the page has no form.
    get "install/compose",                        to: "compose#show",   as: :compose
    get "u/:handle",                              to: "users#show",     as: :user,    constraints: { handle: /[a-z0-9][a-z0-9-]*/i }
    get "u/:handle/:slug",                        to: "projects#show",  as: :project, constraints: { handle: /[a-z0-9][a-z0-9-]*/i }
    # STAGE 4, S4-5: THE VISITOR'S FILE PAGE AND ITS GEOMETRY POLL. BOTH MUST BE DECLARED ABOVE THE
    # BYTE ROUTE BELOW AND THE ORDER IS THE WHOLE GUARD: `files/:id(/*filename)` matches
    # `/files/abc/view` with `filename: "view"`, and `:filename` is decorative to the server (#show
    # resolves the node from :id alone), so declared the other way round this URL would serve THE
    # BYTES with a 200 and nothing anywhere to say so. Pinned by assert_recognizes in
    # public_file_view_test.rb.
    get "u/:handle/:slug/files/:id/view",         to: "files/views#show", as: :file_view, constraints: { handle: /[a-z0-9][a-z0-9-]*/i }
    # The Measure view's coordinate payload, REPORT-ONLY: unlike Files::GeometriesController#show this never
    # enqueues, because a poll a stranger can issue must not be a write (§14h's own rule for a
    # `failed` row, and ThumbnailMap's required `backfill:` flag). The page enqueues on the RENDER.
    get "u/:handle/:slug/files/:id/geometry",     to: "files/geometries#show", as: :file_geometry, constraints: { handle: /[a-z0-9][a-z0-9-]*/i }
    # THE VISITOR'S FILE PAGE'S PREVIEW AREA ALONE (2026-11-19, embedded files), framed by a published
    # project's File block. Above the byte route for `view`'s reason: `files/:id/embed` would otherwise
    # match it with `filename: "embed"` and serve the BYTES.
    get "u/:handle/:slug/files/:id/embed",        to: "files/embeds#show", as: :file_embed, constraints: { handle: /[a-z0-9][a-z0-9-]*/i }
    # HARDENING (2026-09-08, tinkerex#278): A FILE'S DERIVED ASSET — its thumbnail, or the Measure
    # payload — through the project's permission and then a SHORT-LIVED service URL, so a picture
    # stops answering when the project stops being public. A public page must never emit
    # `url_for(preview.asset)`: that is an unauthenticated blob URL that never expires. Above the byte
    # route for the same reason `view` and `geometry` are; the `kind` constraint is the whole
    # vocabulary, so an unknown kind is a routing 404 rather than a query.
    get "u/:handle/:slug/files/:id/preview/:kind", to: "files/previews#show", as: :file_preview,
        constraints: { handle: /[a-z0-9][a-z0-9-]*/i, kind: /thumbnail|geometry/ }
    # `filename` IS ONE SEGMENT (hardening, 2026-09-08; found in Task A). Unconstrained, the glob
    # swallowed `preview/other` — a kind the route above refuses — as `filename: "preview/other"` and
    # served the file's own BYTES with a 200 behind a URL that says "preview": the same trap the
    # `view`/`geometry` ordering comment describes, one segment deeper. A filename is a leaf name and
    # never holds a slash, so nothing a real URL needs is lost; public_preview_test.rb pins the 404.
    get "u/:handle/:slug/files/:id(/*filename)",  to: "files#show",     as: :file,    constraints: { handle: /[a-z0-9][a-z0-9-]*/i, filename: /[^\/]+/ }, format: false
    # STAGE 3, S3-6. These three DO parse a format, which is why `format: false` is deliberately
    # absent here and present one line up: `/feed.atom`, `/bundle.json` and `/bom.csv` are how a
    # reader, a fetch and a spreadsheet each name what they want, and the `defaults:` makes the
    # bare path answer the same thing. They cannot collide with the file route above — that one is
    # `/files/:id`, these are leaves of their own.
    get "u/:handle/:slug/feed",                   to: "feeds#show",     as: :feed,    constraints: { handle: /[a-z0-9][a-z0-9-]*/i }, defaults: { format: :atom }
    get "u/:handle/:slug/bundle",                 to: "bundles#show",   as: :bundle,  constraints: { handle: /[a-z0-9][a-z0-9-]*/i }, defaults: { format: :json }
    get "u/:handle/:slug/bom",                    to: "boms#show",      as: :bom,     constraints: { handle: /[a-z0-9][a-z0-9-]*/i }, defaults: { format: :csv }
  end

  # --- Maker: Models (3D-print model library; server-rendered web UI, session auth) ---
  # A curated view over library files at Models/<slug>/. `create` is the JSON import endpoint the
  # importer Stimulus controller calls; there is no plain-HTML create (import IS the new flow).
  # Since slice 5 `index` 301s to the Library's 3D models view (`files/models`, above `resources
  # :files`) and `show` 302s to a model's folder when it shows the model strip (Model::Folder).
  # THESE THREE ARE DECLARED BEFORE THEIR PARENT `resources`, AND THE ORDER IS LOAD-BEARING.
  # `/models/shelves` and `/inventory/suppliers` are static segments under a resourceful path, so a
  # parent declared first matches them as `models#show id=shelves` and `inventory_items#show
  # id=suppliers` — a 404 on a page that exists, which is exactly how the suite reported it when
  # they were moved here on 2026-09-10 and left below.
  #
  # /models/shelves WAS THE PAGE FROM 2026-09-10 TO SLICE 5 — a maker's bookmarks and anything that
  # linked it keep working. Declared before `resources :models`, or it matches models#show id=shelves.
  # It lands on `settings/shelves`, which since 2026-10-20 is the Shelves page for project folders
  # (the model catalog's shelves it once served are Model::Intake::SHELVES, fixed in code).
  # THE REVERSE REDIRECT IS GONE AND MUST STAY GONE: the 2026-09-10 move left
  # `settings/shelves → /models/shelves` here, and anywhere above the namespace it matches before
  # the page does — /settings/shelves 301s to /models/shelves, which 301s back, forever.
  # moved_reference_pages_test.rb asserts both directions.
  get "models/shelves", to: redirect("/settings/shelves")
  # UNDER /inventory BECAUSE THAT IS WHAT THEY SERVE (2026-09-10): SECTIONS lit Inventory while the
  # URL said settings. The redirect keeps the old path alive. Unlike shelves, these stay: Inventory
  # is still a section with its own sidebar place, so the URL and the lit item still agree there.
  # `edit`/`update` (UX audit 2026-11-01, E5): a supplier or location is renamed and annotated on a
  # page of its own; the list stays the place to add and remove.
  resources :suppliers, only: %i[index create edit update destroy], path: "inventory/suppliers"
  get "settings/suppliers", to: redirect("/inventory/suppliers")
  resources :locations, only: %i[index create edit update destroy], path: "inventory/locations"
  get "settings/locations", to: redirect("/inventory/locations")

  resources :models do
    # NOT shallow: a shallow member route here would collapse to DELETE /attachments/:id and
    # collide with the pre-existing shallow `resources :attachments` under :projects (first
    # definition wins, leaving this one unreachable). Non-shallow keeps it at
    # /models/:model_id/attachments/:id (helper model_attachment_path) — distinct and correct.
    # The collection route model_attachments_path (POST /models/:model_id/attachments) is
    # identical either way, so the importer's attach step is unaffected.
    resources :attachments, only: %i[create destroy], module: :models
    resources :print_runs, only: %i[create destroy], module: :models, shallow: true
    # A MODEL'S PROJECTS (2026-10-21, attach-a-model spec): attach (create) and detach (destroy).
    # NOT shallow, for the reason `attachments` above is not: a shallow DELETE /projects/:id would
    # be projects#destroy. `:id` is the PROJECT's slug.
    resources :projects, only: %i[create destroy], module: :models
  end



  # --- Inventory (stage 2, S2-3): the web half of the maker inventory the v1 API already serves.
  # `path: "inventory"` keeps the URL singular while the helpers stay inventory_item(s)_path; the
  # Adjust door is a member POST named like the API's (`adjust`), and both go through
  # InventoryTransaction.apply! -- the ledger has no update or destroy route on purpose. ---
  resources :inventory_items, path: "inventory" do
    post :adjust, on: :member, to: "inventory_items/adjustments#create"
  end


  # --- Saved calculations (2026-10-21; plan 2026-10-21-calculator-modal.md). `new` is the calculator
  # modal's Save-to-project form, fetched into a lazy frame only when the maker opens it, so the
  # layout that renders the modal on every page reads no project list; `create` answers that frame.
  # `update` (the label) and `destroy` are the project page's Calculations panel. Top level rather
  # than nested under a project because the form CHOOSES the project — the URL cannot name it first.
  resources :calculations, only: %i[new create update destroy]


  # --- Tags and search (stage 2, S2-5). One results page for everything, driven from the top bar;
  # a page per tag. A tag name is whatever Tag normalized (stripped, downcased) and may hold
  # a dot, so the segment constraint is "anything but a slash". ---
  get "search", to: "search#index", as: :search
  get "tags/:name", to: "tags#show", as: :tag, constraints: { name: %r{[^/]+} }


  # --- The settings hub (stage 2, S2-6): one door onto the reference pages above, the account page
  # and the theme. `resource` (singular) so the URL is /settings with no id; the controller name is
  # explicit because Rails would otherwise pluralize it. Tags get their settings list here, beside
  # the public page a tag already has at /tags/:name. `update` (2026-11-24) is the hub's one write,
  # the account's version-stack default (SettingsController#update). ---
  resource :settings, only: %i[show update], controller: "settings"
  namespace :settings do
    resources :tags, only: %i[index destroy]
    # THE SHELVES (2026-10-20): the folders the intake sweep files into inside each project, one
    # card each with its extensions, its default view and its group. This page WAS Filing
    # (/settings/filing, which now redirects here); the model catalog's old shelves page that held
    # this path became Model::Intake::SHELVES, fixed in code. /models/shelves still lands here.
    resources :shelves, only: %i[index create update destroy]
    resources :shelf_groups, only: %i[create update destroy], path: "shelf-groups"
    get "filing", to: redirect("/settings/shelves")
    # The extension chips' own doors (stage 3, S3-1; stage 4, S4-2) under their old path. No index:
    # the page is Shelves. `update` stays routed with no control on the page (its tests drive it).
    resources :filing_rules, only: %i[create update destroy], path: "filing"
    # STAGE 3, S3-4: the handle is claimed on the Account page (users/registrations/edit) through
    # its own form, because Devise's update demands the current password and a handle is not a
    # credential.
    resource :handle, only: :update
    # ACCOUNTS (2026-10-21): an admin lists and adds accounts on the index, and changes one on its own
    # page (`edit`), which the three member actions post from. No `show` and no `update`: each change
    # has its own door and its own words (Settings::UserPasswords/UserAdmins/UserDevicesController).
    resources :users, only: %i[index create edit destroy] do
      member do
        patch :reset_password, to: "user_passwords#update"
        patch :set_admin, to: "user_admins#update"
        # Pentest H1b (2026-10-22): an admin signs one of this account's desktop devices out.
        delete "devices/:device_id", to: "user_devices#destroy", as: :revoke_device
      end
    end
    # YOUR OWN DEVICES (pentest H1b, 2026-10-22; assistants 2026-11-04): the list, Connect an assistant, and Sign out per row.
    resources :devices, only: %i[index create destroy]
    # K (2026-10-20): which folder under the mount is the share library. Singular, like /settings
    # itself; `controller:` because Rails would otherwise pluralise it to `libraries`. `children` is
    # the chooser's path-based data source (LibraryChildrenController#index is the node-based one).
    resource :library, only: %i[show update], controller: "library" do
      get :children, to: "library_children#index"
    end
  end
  get "help", to: "help#show", as: :help

  # THE ONBOARDING WIZARD (2026-11-09; docs/superpowers/specs/2026-11-09-onboarding-wizard-design.md).
  # The track lives in the URL and THE CONSTRAINT IS ITS ONLY CHECK: anything but `files` or `models`
  # is a 404 before a Welcome::* controller runs, which renders a track's pages by comparing against
  # "models" and would otherwise show the files track for any word at all.
  get  "welcome",      to: "welcome#show",          as: :welcome
  post "welcome/skip", to: "welcome/skips#create",  as: :welcome_skip
  scope "welcome/:track", constraints: { track: /files|models/ } do
    get  "tour",    to: "welcome/tours#show",          as: :welcome_tour
    get  "project", to: "welcome/projects#new",        as: :welcome_project
    post "project", to: "welcome/projects#create"
    get  "files",   to: "welcome/files#show",          as: :welcome_files
    get  "done",    to: "welcome/completions#show",    as: :welcome_done
  end

  # --- Addons (Tools) — the /tools gallery + every addon's UI ---
  # EVERY addon is now manifest-driven and served by the generic surface (Tools::AddonsController,
  # `tools/:key` below). `generators`, `boxes` and — last — `openscad` have all migrated, so no
  # addon has a controller or routes of its own any more, and adding one needs no edit to this file.
  get "tools", to: "tools/home#index", as: :tools
  # The New ▾ menu's tool entries, for its lazy frame. ABOVE `tools/:key`, or "new_menu" would be
  # read as an addon key.
  get "tools/new_menu", to: "tools/new_menus#show", as: :tools_new_menu
  # A file page's "Open in <tool>" buttons, for its lazy frame (host level 4). TWO SEGMENTS, so it
  # is exactly the route the `tools/:key` block's comment below exists for: declared ABOVE that
  # wildcard, or "open_with" is read as an addon key and the frame fills with a 404 — a 404 for a
  # route that is right there in this file. home_controller_test.rb's open_with tests are the
  # mutation check: move this line below `tools/:key` and they go red.
  get "tools/open_with", to: "tools/open_with_menus#show", as: :tools_open_with
  # THE MATERIAL ESTIMATE (2026-11-22; spec 2026-11-22-material-estimate-design.md), a BUILT-IN tool
  # with a page of its own. Two-segment `/tools/*` routes, so ABOVE `tools/:key` for the reason that
  # block states: below it, "material" is read as an addon key. The key is reserved in
  # Addons::Registry::RESERVED_KEYS, so no addon can be shadowed by these silently.
  get  "tools/material",         to: "tools/materials#show",    as: :tools_material
  post "tools/material",         to: "tools/materials#create"
  post "tools/material/measure", to: "tools/material_measurements#create", as: :tools_material_measure

  # A TOOL'S SIDEBAR PIN (2026-10-22; Tools::PinsController). Any tool: an addon by its key, or
  # `calculator`, the built-in modal, which has no `tools/:key` page of its own — this path was its
  # alone first (2026-10-21) and keeps its URL. Three segments, so `tools/:key` (two) cannot shadow
  # it, and above that block anyway, as its comment asks of every /tools route; the only other
  # three-segment one, `tools/:key/states`, is GET and names a different literal.
  post "tools/:key/pin", to: "tools/pins#create", as: :tools_pin
  delete "tools/:key/pin", to: "tools/pins#destroy"

  # The params behind ANY addon state, as a download. ONE route for every addon: `AddonState`
  # is addon-agnostic (`data` IS each addon's own shape), so there is nothing per-addon to branch on.
  # Declared at top level so the helper reads like its `tools_addon_*` siblings below.
  #
  # ITS LAST HOST-SIDE CALLER WENT WITH THE OPENSCAD SHOW PAGE (which rendered
  # `tools/shared/_params`, the only view that ever linked here). The endpoint is deliberately KEPT:
  # it is addon-agnostic, it still serves any addon's saved state to a bundle that asks, and
  # deleting a working download endpoint is a user-visible removal the migration does not require.
  # So "no caller in this repo" is the intended state, not rot — do not read it as dead code.
  get "tools/addon_states/:id/params", to: "tools/addon_params#show", as: :tools_addon_params

  # DECLARED LAST, AND THAT IS STILL LOAD-BEARING — THOUGH ITS JUSTIFICATION HAS CHANGED. `tools/:key`
  # matches any TWO-segment /tools/* path, so it collides with ANY two-segment `/tools/*` route
  # declared after it — route recognition is first-match-wins by declaration order, regardless of
  # which named helper built the URL.
  #
  # WHAT CHANGED: this ordering used to protect live siblings. It no longer protects anything that
  # exists. `boxes` and `generators` migrated first, and `openscad` — the last hand-written
  # two-segment `/tools/*` route, and the one this comment previously named as "the one sibling left
  # for this ordering to protect" — is now gone too. `tools/:key` matching `key="openscad"` is the
  # CORRECT resolution, not a collision.
  #
  # SO WHY KEEP THE ORDER? Because it is the invariant a FUTURE two-segment `/tools/*` route needs,
  # and the failure it prevents is a 404 on a route that is right there in this file — read as "my
  # route isn't registered", which sends you to look at the wrong thing. Anything two-segment added
  # under /tools must go ABOVE this block or it is unreachable. The three multi-segment routes below
  # (`states`, `file/:node_id`, `asset/*path`) sit above for tidiness, not safety — see the
  # segment-count note.
  #
  # THE MUTATION CHECK, KEPT BECAUSE IT IS THE EVIDENCE AND IT IS NO LONGER REPRODUCIBLE HERE. Done
  # for real against `boxes` while it still had its own `resources :boxes` block: moving `tools/:key`
  # above it turned `bin/rails test test/controllers/tools/boxes_controller_test.rb` from green to
  # 12 failures + 2 errors, all 404s/UrlGenerationErrors where `/tools/boxes` and `/tools/boxes/:id`
  # used to resolve, because `tools/:key` (key="boxes") beat that block's own index route to the
  # match. Restoring this order fixed it. With no hand-written sibling left there is nothing to
  # re-run that against — which is exactly why the anecdote stays written down.
  #
  # IT DOES NOT COLLIDE WITH `tools/addon_states/:id/params`: that path has four segments and Rails
  # requires a segment-count match, so no ordering hazard exists between them — moving `tools/:key`
  # above that one specific route left `addon_params_controller_test.rb` green. (An earlier draft of
  # this comment claimed the opposite; verified false with
  # `Rails.application.routes.recognize_path`.) That is still true and is the reason the
  # four-segment routes below are safe wherever they sit.
  #
  # An addon reaching its sidecar. The manifest names WHICH service; the host's own env says WHERE —
  # a manifest-supplied URL would be an SSRF primitive aimed at the internal network (spec §4.1).
  # ONE PATH, TWO VERBS, ONE PRIVATE METHOD (Tools::AddonServicesController#proxy): GET is #show, POST
  # is #create. Only the GET line names the helper, as the single `match` it replaced did for both.
  get  "tools/:key/service/:service/*path", to: "tools/addon_services#show",
       as: :tools_addon_service, format: false
  post "tools/:key/service/:service/*path", to: "tools/addon_services#create", format: false

  # An addon's own saved states (AddonState rows), as JSON — a bundle has no database access
  # of its own, so this is how it lists a user's prior saves. Scoped BOTH by addon_key and by
  # current_user in the controller — a DATA-SCOPING rule, not a boundary between one addon and
  # another's saved work (a bundle can call another addon's own /tools/<other-key>/states directly,
  # no states_key required — audit §2.1, docs/AUDIT-2026-08-03.md); current_user is what actually
  # keeps one user's rows from a stranger's. Lives above the tools/:key wildcard for the same reason
  # the service route does.
  get "tools/:key/states", to: "tools/addon_states#index", as: :tools_addon_states

  # ONE saved state's revision history, newest first. FIVE segments, so — unlike the two-segment
  # routes this block's long comment is about — it has no ordering hazard with the `tools/:key`
  # wildcard at all: Rails requires a segment-count match, the same reason
  # `tools/addon_states/:id/params` is safe wherever it sits.
  #
  # NOR DOES EITHER GLOB ROUTE REACH IT, for two independent reasons — the second matters because
  # only ONE of the globs is above this line. `tools/:key/service/:service/*path` is declared above
  # and `tools/:key/asset/*path` below, and a route declared LATER cannot shadow one declared
  # earlier, so `asset` could not take this path whatever it matched. Neither could anyway: both
  # pin their third segment to a literal ("service", "asset") and this path's third segment is
  # "states". So it sits here to keep the addon surface in one block, not because the order
  # protects it.
  #
  # LAZY BY DESIGN, WHICH IS WHY IT IS A SECOND ENDPOINT RATHER THAN A KEY ON THE STATES LIST. A 20-revision
  # history of 40-param snapshots, for every saved box, would bloat a gallery's first paint with
  # data nobody has expanded — and the states list's one-entry-per-box shape is itself the compatibility
  # promise to every published bundle (§14c).
  get "tools/:key/states/:id/revisions", to: "tools/addon_state_revisions#index",
      as: :tools_addon_state_revisions

  # ONE library file's bytes, for an addon whose manifest declares `library:read`. Four segments, so
  # unlike the two-segment sibling routes above there is no ordering hazard with `tools/:key` at all
  # (Rails requires a segment-count match, the same reason tools/addon_states/:id/params is safe) —
  # it sits here to keep the addon surface in one block, not because the order protects it.
  #
  # `format: false` because a node_id is opaque. Today it is a dot-free UUID, but if one ever
  # carried a dot Rails would slice it off as a format segment and the lookup would 404 for a file
  # that is right there — a silent failure, for a format this endpoint never negotiates.
  get "tools/:key/file/:node_id", to: "tools/addon_files#show", as: :tools_addon_file, format: false

  # `format: false` on the asset route stops Rails stripping ".js" from the path as a format segment.
  get  "tools/:key/asset/*path", to: "tools/addon_assets#show", as: :tools_addon_asset, format: false
  post "tools/:key",             to: "tools/addons#create"
  get  "tools/:key",             to: "tools/addons#show",  as: :tools_addon

  # TEST/DEV-ONLY confirmed-account signup seam for the Rust integration tests. Mounted when
  # the explicit ENABLE_TEST_SIGNUP flag is set (off by default) OR in any non-production env —
  # so a self-hosted NON-production test/dev deploy (e.g. the Unraid box, which runs as
  # RAILS_ENV=production for deploy reasons) can opt in via the flag. The controller re-checks
  # the flag at request time. NEVER set ENABLE_TEST_SIGNUP on the real managed SaaS production.
  if ENV["ENABLE_TEST_SIGNUP"].present? || !Rails.env.production?
    post "v1/test/users", to: "v1/test_users#create"
  end

  # --- v1 API (device-token) ---
  # THIS APP SERVES THE CLIENT HALF OF THE SYNC PROTOCOL ONLY (§6). /v1/changes, /v1/tree,
  # /v1/commit, /v1/commit/:id/finalize, /v1/chunks/*, /v1/conflicts, /v1/locks, /v1/trash,
  # /v1/nodes and /v1/share_links are NOT routed here — a device syncs against the standalone
  # sync server (chaim354/tinkerex-sync). What remains under /v1 is this app's own: the maker
  # layer, plus the device endpoints, which stay host-owned because a device token is the only
  # credential the whole API accepts (§14j).
  # THE MCP DOOR (2026-11-04, spec 2026-11-04-mcp-server-design). POST carries one JSON-RPC
  # message; GET and DELETE answer the transport spec's shapes for a server with no session
  # (McpController). Device-token authed like /v1, never the web session.
  post   "mcp", to: "mcp#create"
  get    "mcp", to: "mcp#show"
  delete "mcp", to: "mcp#destroy"
  namespace :v1 do
    # Device enrollment by login (the Dropbox model): email+password -> a device token.
    # Replaces the pairing-code flow. No Bearer auth — the credentials ARE the auth.
    post "devices/login", to: "devices/logins#create"
    # Direct add-a-device for an already-authenticated device (keeps its Bearer-authed path).
    resources :devices, only: [ :create ]

    # Drawn twice, below: at /v1/<resource>, and again under /v1 + /maker, where these
    # endpoints lived while the app's models sat in a Maker namespace.
    maker_api = lambda do
      resources :items, only: %i[index show create update destroy] do
        resources :file_attachments, only: %i[create destroy], shallow: true
        resources :taggings, only: %i[create destroy], shallow: true
      end
      resources :tags, only: %i[index create destroy]
      resources :collections, only: %i[index create update destroy] do
        member do
          get  "items", to: "collections/items#index"
          post "items", to: "collections/items#create"
          delete "items/:item_id", to: "collections/items#destroy"
        end
      end
      resources :tasks, only: %i[index show create update destroy]
      resources :projects, only: %i[index show create update destroy] do
        resources :build_log_entries, only: %i[index create destroy], shallow: true
        resources :file_attachments, only: %i[create destroy], shallow: true
      end
      resources :locations, only: %i[index show create update destroy]
      resources :suppliers, only: %i[index show create update destroy]
      resources :inventory_items, only: %i[index show create update destroy] do
        member do
          post "adjust", to: "inventory_items/adjustments#create"
          get  "transactions", to: "inventory_items/transactions#index"
        end
        collection { get "low_stock", to: "inventory_items/low_stock_items#index" }
      end
      resources :previews, only: %i[index create]
      resources :projects, only: [] do
        resources :boms, only: %i[index create], shallow: true
      end
      resources :boms, only: %i[show update destroy] do
        member { get "rollup", to: "boms/rollups#show" }
        resources :bom_lines, only: %i[index create update destroy], shallow: true
      end
    end

    maker_api.call
    # The old paths, kept because an installed desktop client cannot be upgraded in step with the
    # server it talks to. Same controllers, old helper names (v1_maker_*). Remove once a client
    # release that uses /v1/<resource> has shipped.
    scope(path: "maker", as: :maker) { maker_api.call }
  end
end
