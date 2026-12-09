Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  # Where the browser POSTs CSP violations. Named, because the policy's `report_uri` is built from
  # this route: a report-uri pointing at a 404 fails silently, and a report-only policy with nothing
  # arriving looks exactly like a policy with no violations.
  post "csp-violation-report" => "csp_reports#create", as: :csp_violation_report

  # Active Storage's direct-upload endpoint, removed. ActiveStorage::DirectUploadsController does not
  # descend from ApplicationController, so it was live and unauthenticated: an anonymous POST minted a
  # real Blob and a signed upload URL, an anonymous write into storage through Rails (CLAUDE.md §15).
  # Nothing in this app uses it; re-enabling it should be a deliberate act.
  #
  # Shadowed here, not via draw_routes = false: Preview's has_one_attached :asset is served with
  # url_for, so the blob routes must survive. An app-drawn route wins over the engine's; verify by
  # driving a real request, since `recognize_path` reports the engine's route for a proc endpoint.
  #
  # The path must be derived, never a literal: the engine scopes its routes to
  # `ActiveStorage.routes_prefix`, so a literal would silently stop shadowing if the prefix were ever
  # configured, reopening the hole. The prefix is set by the engine's initializer before routes are
  # drawn, so reading it here is safe.
  #
  # `bin/rails routes` still lists the engine's entry further down. It is shadowed, not removed; its
  # presence there does not mean the hole is open.
  post "#{ActiveStorage.routes_prefix}/direct_uploads", to: proc { |_env|
    [ 404, { "content-type" => "text/plain" }, [ "Not Found" ] ]
  }

# --- An HTML file from the library, served to run ---
# SandboxController: a signed token instead of the session, an enforcing CSP `sandbox` policy on every
# response, and `*path` resolved inside the HTML file's own folder (HtmlSandbox). `format: false` so
# `app.min.js` is a path, never a `js` format sliced off `app.min`.
get "sandbox/:token/*path", to: "sandbox#show", as: :sandbox, format: false

# --- Web UI ---
# The front door has three answers. Signed out where demo mode is on (Tinkerex::Landing.enabled?),
# `/` is the marketing landing; signed out anywhere else it is the sign-in card; signed in it is
# Recent. Both constraints are read per request, never at boot: whether demo mode is on comes from
# the environment, and Tinkerex::Demo's rule is that nothing memoises it.
#
# Declared in this order because routes match in declaration order: the landing first, or the card
# answers every visitor; both before `root`, or a visitor is redirected to /users/sign_in
# (landing_test.rb). `root` keeps its name, so `root_path` still means "/".
#
# The landing's constraint is a nested `constraints` block, never a `constraints:` option on its
# `root`: a callable route-level constraint replaces the enclosing scope's rather than joining it,
# which would drop `unauthenticated` and send a signed-in user to LandingsController (a 500). Nested
# blocks accumulate.
unauthenticated(:user) do
  constraints(->(_request) { Tinkerex::Landing.enabled? }) { root to: "landings#show", as: :landing_root }
end
devise_scope(:user) { unauthenticated(:user) { root to: "users/sessions#new", as: :unauthenticated_root } }
root to: "home#index"

  # --- Human-identity web auth (Devise) ---
  # Governs the server-rendered web UI only; the v1 API is device-token. Custom controllers keep our
  # redirect copy and the OmniAuth seam.
  devise_for :users,
             controllers: {
               sessions:           "users/sessions",
               registrations:      "users/registrations",
               confirmations:      "users/confirmations",
               passwords:          "users/passwords",
               omniauth_callbacks: "users/omniauth_callbacks"
             }
  # The public demo's one click (Tinkerex::Demo). Inside `devise_scope` because `sign_in` needs the
  # :user mapping; drawn everywhere, 404 without a demo.
  devise_scope(:user) { post "demo", to: "demo_sessions#create", as: :demo_session }

  # Trash: list tombstoned nodes, and restore.
  resources :trash, only: %i[index] do
    member { post "restore", to: "trash/restores#create" }
  end

  # The file library. Two upload routes, because each deployment has exactly one flow: `create` takes
  # the bytes for a share/s3 library, begin+finalize is chunk_remote's two-phase presigned flow. Each
  # is capability-gated, so the wrong one for this deployment answers 501. `update` is the editor's
  # Save, a PATCH because `replace: true` reuses the node, which keeps every attachment, BOM link and
  # tag pointing at it (§14a).
  #
  # The 3D models view has its own path, not ?view=models: `view` is the list/grid toggle and lives
  # in a cookie, so a "models" value would stick to every folder link. Declared before
  # `resources :files`, or /files/models matches files#show id=models.
  get "files/models", to: "files/models#index", as: :files_models
  # The laser, CNC and design places, declared before `resources :files` for the same reason, and
  # constrained to the places' keys (derived, not listed), so no other word is taken from files#show.
  get "files/:place", to: "files/places#index", as: :files_place,
                      constraints: { place: Regexp.union(Library::Places::KEYS) }
  resources :files, only: %i[index create show update destroy] do
    collection do
      # The two-phase presigned upload (chunk_remote).
      post "begin_upload",    to: "files/uploads#create"
      post "finalize_upload", to: "files/uploads#update"
      # On-demand reconcile for a scannable (share/s3) library; chunk_remote refuses.
      post "rescan", to: "files/scans#create"
      # Thumbnail state for a batch of node ids (JSON), for the grid's poll-until-ready.
      get "thumbnails", to: "files/thumbnails#index"
      # When the last scan finished (JSON), polled after a Rescan.
      get "scan_status", to: "files/scans#show"
    end
    member do
      get "blob", to: "files/blobs#show"
      # The file page's preview area alone, in a bare layout: what a project's File block frames.
      get "embed", to: "files/embeds#show"
      # KiCanvas identifies a schematic or board by the fetched URL's own trailing extension, not by
      # the bytes, so the plain `blob` route (no extension) is never recognised. Same node, same
      # auth, same action; `:filename` is never looked up. `format: false`, or Rails slices
      # ".kicad_sch" off as a format.
      get "blob/*filename", to: "files/blobs#show", as: :named_blob, format: false
      # The .lbrn2 Measure view's coordinate payload, a second preview kind for the same node. This
      # action only reports where the payload is; the bytes leave via the blob URL.
      get "geometry", to: "files/geometries#show"
      # The Library's right-hand panel for one selected file, a Turbo Frame body without the layout.
      get "inspector", to: "files/inspectors#show"
      # History is fetched, not rendered inline, so the file page never waits on a git walk.
      get "history", to: "files/histories#show"
      # One commit's bytes for this file, and a restore of them. The `oid` constraint is part of the
      # surface: it keeps `history/:oid` from swallowing other two-segment paths, and a junk oid is a
      # routing 404. It also binds URL generation: a placeholder must be hex-shaped or `url_for` raises.
      get  "history/:oid", to: "files/revisions#show", as: :history_blob,
           constraints: { oid: /[0-9a-f]{7,40}/ }
      post "restore/:oid",  to: "files/restores#create", as: :restore,
           constraints: { oid: /[0-9a-f]{7,40}/ }
      patch "rename", to: "files/renames#update"
      patch "move",   to: "files/moves#update"
    end
    # An .xlsx's grid and its save: /files/:file_id/spreadsheet, Files::SpreadsheetsController.
    resource :spreadsheet, only: %i[show update], module: :files
  end

  # --- A text file made from nothing ---
  #
  # Its own door, not a parameter on FilesController#create, which takes bytes off a multipart form.
  #
  # Three segments, which is why this resolves although it sits after `resources :files`: every
  # member route above is named, and the collection ones are two segments. A member route spelled
  # `:id/:action` would swallow this.
  namespace :files do
    resources :text_files, only: %i[new create]
    # A model zip unpacked by the top bar's Upload. The browser unzips and uploads each entry
    # through the ordinary doors; these only make the folders and nudge the catalog, so no zip byte
    # reaches Rails (§15). Two segments, POST only: nothing in `resources :files` matches them.
    post "unpack_folder", to: "unpacks#create", as: :unpack_folder
    post "unpacked",      to: "unpacked_folders#create", as: :unpacked
  end

  # --- Review and commit, for a repository the maker brought (session-authed, never the v1 API,
  # §14d). Keyed by the repository root node id: eligibility is "inside a working tree", not projects.
  #
  # `head_blob` ships HEAD's bytes for one path so the browser can diff them against the working
  # tree it already fetches from /files/:id/blob. The server ships two blobs and diffs neither.
  get  "repos/:root_id/commit",    to: "repo_commits#show",      as: :repo_commit
  post "repos/:root_id/commit",    to: "repo_commits#create"
  get  "repos/:root_id/head_blob", to: "repo_head_blobs#show",   as: :repo_head_blob

  # The repository-wide history list, reached from the file page's repository panel. A new page
  # needs a door to it, or nobody finds it.
  get  "repos/:root_id/history",   to: "repo_histories#show",     as: :repo_history

  # --- Library browse (session-authed JSON; data source for the reusable folder/file chooser) ---
  get  "library/children", to: "library_children#index", as: :library_children
  post "library/folders",  to: "library_folders#create", as: :library_folders

  # --- Per-file notes (keyed by node_id, session auth) ---
  post "files/:node_id/notes", to: "notes#create", as: :file_notes
  resources :notes, only: %i[destroy]

  # --- Per-file links, the same shape as notes: a create's subject is a node_id, a destroy's a row id.
  post "files/:node_id/links", to: "files/links#create", as: :file_links
  resources :file_links, only: %i[destroy], controller: "files/links"

  # --- A file's preview chosen in the 3D viewer: POST takes the viewer's PNG; DELETE hands the
  # thumbnail back to the renderer (Files::PreviewsController).
  post   "files/:node_id/preview", to: "files/previews#create",  as: :file_preview
  delete "files/:node_id/preview", to: "files/previews#destroy"

  # --- Pull a file out of its version stack (POST), and put it back (DELETE).
  post   "files/:node_id/stack_exclusion", to: "files/stack_exclusions#create", as: :file_stack_exclusion
  delete "files/:node_id/stack_exclusion", to: "files/stack_exclusions#destroy"

  # Sidebar places. `:id` is the folder's node_id, not the row's, so Unpin names the folder it
  # unpins and a stale row id can never unpin the wrong one.
  resources :pins, only: %i[create destroy]

  # --- Projects (server-rendered web UI, session auth, never the v1 API) ---
  resources :projects do
    # Return an archived project to the live list. A member PATCH, not an update to `status`: the
    # web form does not expose status.
    patch :unarchive, on: :member, to: "projects/archives#destroy"
    # Adopt in place: a folder anywhere in the library becomes a project without moving. A
    # collection route because there is no project yet; the folder rides as params[:node_id]. Under
    # `projects/` so the rail lights Projects with no ShellHelper::SECTIONS entry.
    post :adopt, on: :collection, to: "projects/adoptions#create"
    # The owner's preview of their public page: a session-authed route here that renders the public
    # partials with a banner, never a bypass in Public:: (which never reads the session, §14d).
    get :preview, on: :member, to: "projects/previews#show"
    # The edit area's Publishing tab, beside Details (`edit`) and Page layout (`layout`). Its form
    # posts to #update.
    get :publishing, on: :member, to: "projects/publishings#show"
    resources :attachments, only: %i[new create destroy], module: :projects, shallow: true do
      # Finish an attach whose auto-move hit a name collision: move the file in under a new name.
      # Its own door although general rename/move doors exist, because it can only ever move a file
      # into the named project's own folder, which is the whole of the conflict prompt's job.
      # `on: :collection` keeps it nested despite `shallow: true`.
      post :relocate, on: :collection, to: "attachment_relocations#create"
    end
    # The add-model picker. `new` only: the attach itself is POST /models/:model_id/projects, one door
    # for both ends.
    resources :models, only: %i[new], module: :projects
    resources :build_log_entries, only: %i[create destroy], module: :projects, shallow: true
    resources :tasks, only: %i[create update destroy], module: :projects, shallow: true
    # The wiring table: connections between two labelled ends, edited inline on the project page.
    resources :connections, only: %i[create update destroy], module: :projects, shallow: true
    # Releases: a snapshot of what the folder held, with a changelog. No update (a release records a
    # moment, so it is deleted and remade) and no `show` (both panels render inline).
    resources :releases, only: %i[create destroy], module: :projects, shallow: true
    # The bill of materials: one BOM per project on the web, the latest revision, created lazily by
    # the first line's POST and never by a GET. `consume` posts through
    # InventoryTransaction.apply!, the ledger's one door.
    resource :bom, only: :show, module: :projects
    resources :bom_lines, only: %i[create destroy], module: :projects, shallow: true do
      post :consume, on: :member, to: "bom_line_consumptions#create"
    end
    # Free-form spreadsheets: create nested, the grid page and its autosave/CSV at /sheets/:id.
    resources :sheets, only: %i[create show update destroy], module: :projects, shallow: true
    # The per-project scan button. Singular: there is no scan record, only a verb. Nested because the
    # project is what the redirect and flash are about.
    resource :scan, only: :create, module: :projects
    # The page's layout, one per project. PATCH writes it (`view[<key>]` is the inline toggle,
    # `layout=<draft JSON>` the editor's Save); DELETE resets it by removing the override, never by
    # writing the current preset into the row.
    resource :panels, only: %i[update destroy], module: :projects
    # The editor is the page: `layout` renders projects#show in edit mode, the same action and loads,
    # so page_query_budget_test.rb pins both with one budget. `layout/panel` renders one panel's body
    # for a view the draft chose but has not saved, through the same action, because the Files panel
    # reads a dozen ivars #show loads and nothing else can render it honestly.
    get :layout, on: :member, to: "projects#show", defaults: { editing: "1" }, as: :edit_layout
    get "layout/panel", on: :member, to: "projects#show", defaults: { editing: "1" }, as: :layout_panel
    # The editor drawer's conversions, read-only and owner-scoped; Save is the panels door above.
    resource :layout, only: [], module: :projects do
      post :yaml, to: "layout_texts#create"
      post :parse, to: "layout_drafts#create"
      # A text block's preview: Markdown in, sanitised HTML out, read-only.
      post :preview, to: "block_previews#create"
    end
    # The README as a door, not a file: singular and taking no node id, it resolves the row from the
    # project's own listing, which is what confines the git-editing exception to documentation
    # (docs/invariants/git-editing.md). Creating README.md is still an update.
    resource :readme, only: :update, module: :projects
    # A new unlisted link: singular and create-only, since rotating the one token is a verb with no
    # id. This is how a link once handed out is withdrawn.
    resource :unlisted_token, only: :create, module: :projects
  end

  # Non-nested attach, for the file page's <select> of projects: a <select> cannot set its form's
  # action, so the project rides as a body param. Projects::AttachmentsController#set_project reads
  # params[:project_id] from either place, so this reaches the same action with no second create path.
  post "attachments", to: "projects/attachments#create", as: :attachments

  # Inline photo upload on a build-log entry (share/s3 multipart write). chunk_remote uploads via
  # /files/{begin,finalize}_upload, then POSTs the node_id to entry_photos below.
  resources :build_log_entries, only: [], module: :projects do
    resources :uploads, only: :create
  end

  # Attach an existing image node to a build-log entry. Explicit routes so the helpers read
  # entry_photos_path / entry_photo_path, which the controller, views and tests use.
  post   "build_log_entries/:build_log_entry_id/photos",
         to: "projects/entry_photos#create", as: :entry_photos
  delete "entry_photos/:id", to: "projects/entry_photos#destroy", as: :entry_photo

  # --- Publishing. Sessionless: every controller here stands on Public::BaseController <
  # ActionController::Base, never ApplicationController (architecture_invariants_test.rb, §14d). `k`
  # is an unlisted project's token, carried as a query param by every link the page renders. ---
  scope module: :public, as: :public do
    get "explore",                                to: "explore#index",  as: :explore
    # The compose generator: GET only, and nothing it shows is posted anywhere.
    get "install/compose",                        to: "compose#show",   as: :compose
    get "u/:handle",                              to: "users#show",     as: :user,    constraints: { handle: /[a-z0-9][a-z0-9-]*/i }
    get "u/:handle/:slug",                        to: "projects#show",  as: :project, constraints: { handle: /[a-z0-9][a-z0-9-]*/i }
    # The visitor's file page. It and the routes below it must be declared above the byte route, and
    # the order is the whole guard: `files/:id(/*filename)` matches `/files/abc/view` with
    # `filename: "view"`, and since the filename is decorative, it would serve the bytes with a 200.
    # Pinned by assert_recognizes in public_file_view_test.rb.
    get "u/:handle/:slug/files/:id/view",         to: "files/views#show", as: :file_view, constraints: { handle: /[a-z0-9][a-z0-9-]*/i }
    # The Measure payload, report-only: a poll a stranger can issue must never be a write (§14h). The
    # page enqueues on the render.
    get "u/:handle/:slug/files/:id/geometry",     to: "files/geometries#show", as: :file_geometry, constraints: { handle: /[a-z0-9][a-z0-9-]*/i }
    # The visitor's preview area alone, framed by a published project's File block. Above the byte
    # route for `view`'s reason.
    get "u/:handle/:slug/files/:id/embed",        to: "files/embeds#show", as: :file_embed, constraints: { handle: /[a-z0-9][a-z0-9-]*/i }
    # A file's derived asset (thumbnail or Measure payload), through the project's permission and
    # then a short-lived service URL, so a picture stops answering when the project stops being
    # public. A public page must never emit `url_for(preview.asset)`, which never expires. Above the
    # byte route; the `kind` constraint is the whole vocabulary, so an unknown kind is a routing 404.
    get "u/:handle/:slug/files/:id/preview/:kind", to: "files/previews#show", as: :file_preview,
        constraints: { handle: /[a-z0-9][a-z0-9-]*/i, kind: /thumbnail|geometry/ }
    # `filename` is one segment. Unconstrained, the glob would take `preview/other` (a kind refused
    # above) and serve the bytes behind a URL that says "preview". A filename never holds a slash
    # (public_preview_test.rb pins the 404). `format: false`: KiCanvas keys on the URL's extension.
    get "u/:handle/:slug/files/:id(/*filename)",  to: "files#show",     as: :file,    constraints: { handle: /[a-z0-9][a-z0-9-]*/i, filename: /[^\/]+/ }, format: false
    # These three do parse a format, so `format: false` is deliberately absent: `/feed.atom`,
    # `/bundle.json` and `/bom.csv` name what each reader wants, and `defaults:` makes the bare path
    # answer the same. They cannot collide with the file route, which is under `/files/:id`.
    get "u/:handle/:slug/feed",                   to: "feeds#show",     as: :feed,    constraints: { handle: /[a-z0-9][a-z0-9-]*/i }, defaults: { format: :atom }
    get "u/:handle/:slug/bundle",                 to: "bundles#show",   as: :bundle,  constraints: { handle: /[a-z0-9][a-z0-9-]*/i }, defaults: { format: :json }
    get "u/:handle/:slug/bom",                    to: "boms#show",      as: :bom,     constraints: { handle: /[a-z0-9][a-z0-9-]*/i }, defaults: { format: :csv }
  end

  # --- Models (3D-print model library; session auth) ---
  # `create` is the JSON import endpoint the importer calls; import is the new flow, so there is no
  # HTML create. `index` 301s to the Library's 3D models view and `show` 302s to a model's folder
  # when it shows the model strip (Model::Folder).
  #
  # The three routes below are declared before their parent `resources`, and the order is
  # load-bearing: `/models/shelves` and `/inventory/suppliers` are static segments under a
  # resourceful path, so a parent declared first matches them as `models#show id=shelves` and
  # `inventory_items#show id=suppliers`, a 404 on a page that exists.
  #
  # /models/shelves keeps old bookmarks working and lands on `settings/shelves`. The reverse redirect
  # must never exist: above the settings namespace it would match first and the two would 301 to
  # each other forever (moved_reference_pages_test.rb asserts both directions).
  get "models/shelves", to: redirect("/settings/shelves")
  # Suppliers and locations live under /inventory because that is the section they serve; the old
  # /settings paths redirect. A supplier or location is edited on a page of its own; the list is
  # where to add and remove.
  resources :suppliers, only: %i[index create edit update destroy], path: "inventory/suppliers"
  get "settings/suppliers", to: redirect("/inventory/suppliers")
  resources :locations, only: %i[index create edit update destroy], path: "inventory/locations"
  get "settings/locations", to: redirect("/inventory/locations")

  resources :models do
    # Not shallow: a shallow member route would collapse to DELETE /attachments/:id and collide with
    # the shallow `resources :attachments` under :projects (first definition wins, leaving this one
    # unreachable). Non-shallow keeps it at /models/:model_id/attachments/:id.
    resources :attachments, only: %i[create destroy], module: :models
    resources :print_runs, only: %i[create destroy], module: :models, shallow: true
    # A model's projects: attach and detach. Not shallow, for the same reason: a shallow DELETE
    # /projects/:id would be projects#destroy. `:id` is the project's slug.
    resources :projects, only: %i[create destroy], module: :models
  end



  # --- Inventory: the web half of the inventory the v1 API serves. `path: "inventory"` keeps the
  # URL singular while the helpers stay inventory_item(s)_path. Adjust goes through
  # InventoryTransaction.apply!; the ledger has no update or destroy route on purpose. ---
  resources :inventory_items, path: "inventory" do
    post :adjust, on: :member, to: "inventory_items/adjustments#create"
  end


  # --- Saved calculations. `new` is the calculator modal's Save-to-project form, fetched into a lazy
  # frame only when opened, so the layout that renders the modal on every page reads no project
  # list. `update` (the label) and `destroy` are the project page's Calculations panel. Top level,
  # not nested, because the form chooses the project: the URL cannot name it first.
  resources :calculations, only: %i[new create update destroy]


  # --- Tags and search. One results page for everything, and a page per tag. A tag name may hold a
  # dot, so the segment constraint is "anything but a slash". ---
  get "search", to: "search#index", as: :search
  get "tags/:name", to: "tags#show", as: :tag, constraints: { name: %r{[^/]+} }


  # --- The settings hub. Singular, so the URL is /settings with no id; `controller:` is explicit
  # because Rails would otherwise pluralize it. `update` writes the account's version-stack default. ---
  resource :settings, only: %i[show update], controller: "settings"
  namespace :settings do
    resources :tags, only: %i[index destroy]
    # The shelves: the folders the intake sweep files into inside each project. /settings/filing and
    # /models/shelves redirect here.
    resources :shelves, only: %i[index create update destroy]
    resources :shelf_groups, only: %i[create update destroy], path: "shelf-groups"
    get "filing", to: redirect("/settings/shelves")
    # The extension chips' doors under their old path. No index: the page is Shelves. `update` stays
    # routed with no control on the page (its tests drive it).
    resources :filing_rules, only: %i[create update destroy], path: "filing"
    # The handle is claimed on the Account page through its own form, because Devise's update
    # demands the current password and a handle is not a credential.
    resource :handle, only: :update
    # Accounts: an admin lists and adds them on the index and changes one on its `edit` page. No
    # `show` and no `update`: each change has its own door and its own words.
    resources :users, only: %i[index create edit destroy] do
      member do
        patch :reset_password, to: "user_passwords#update"
        patch :set_admin, to: "user_admins#update"
        # An admin signs one of this account's desktop devices out.
        delete "devices/:device_id", to: "user_devices#destroy", as: :revoke_device
      end
    end
    # Your own devices: the list, Connect an assistant, and Sign out per row.
    resources :devices, only: %i[index create destroy]
    # Which folder under the mount is the share library. `controller:` because Rails would pluralise
    # it. `children` is the chooser's path-based data source (LibraryChildrenController is node-based).
    resource :library, only: %i[show update], controller: "library" do
      get :children, to: "library_children#index"
    end
  end
  get "help", to: "help#show", as: :help

  # The onboarding wizard. The track lives in the URL and the constraint is its only check: anything
  # but `files` or `models` is a 404 before a Welcome::* controller runs, which would otherwise show
  # the files track for any word.
  get  "welcome",      to: "welcome#show",          as: :welcome
  post "welcome/skip", to: "welcome/skips#create",  as: :welcome_skip
  scope "welcome/:track", constraints: { track: /files|models/ } do
    get  "tour",    to: "welcome/tours#show",          as: :welcome_tour
    get  "project", to: "welcome/projects#new",        as: :welcome_project
    post "project", to: "welcome/projects#create"
    get  "files",   to: "welcome/files#show",          as: :welcome_files
    get  "done",    to: "welcome/completions#show",    as: :welcome_done
  end

  # --- Addons (Tools): the /tools gallery and every addon's UI ---
  # Every addon is manifest-driven and served by the generic surface (`tools/:key` below), so adding
  # one needs no edit to this file.
  #
  # `tools/:key` matches any single segment after /tools/ and is declared last: routes match
  # first-wins in declaration order, so any other one-segment /tools/<name> route must go above it
  # or it is unreachable, a 404 for a route that is right there in this file. Routes with a
  # different segment count cannot collide with it (Rails requires a segment-count match).
  get "tools", to: "tools/home#index", as: :tools
  # The New ▾ menu's tool entries, for its lazy frame. Above `tools/:key`.
  get "tools/new_menu", to: "tools/new_menus#show", as: :tools_new_menu
  # A file page's "Open in <tool>" buttons, for its lazy frame. Above `tools/:key`, or "open_with"
  # reads as an addon key (home_controller_test.rb's open_with tests go red if moved).
  get "tools/open_with", to: "tools/open_with_menus#show", as: :tools_open_with
  # The Material estimate, a built-in tool. Above `tools/:key`; the key is also reserved in
  # Addons::Registry::RESERVED_KEYS, so no addon can be shadowed by these silently.
  get  "tools/material",         to: "tools/materials#show",    as: :tools_material
  post "tools/material",         to: "tools/materials#create"
  post "tools/material/measure", to: "tools/material_measurements#create", as: :tools_material_measure

  # A tool's sidebar pin: an addon by its key, or `calculator`, the built-in modal, which has no
  # `tools/:key` page of its own. Three segments.
  post "tools/:key/pin", to: "tools/pins#create", as: :tools_pin
  delete "tools/:key/pin", to: "tools/pins#destroy"

  # The params behind any addon state, as a download; one route for every addon, since `data` is
  # each addon's own shape. No view in this repo links it, and that is intended: it serves any
  # addon's saved state to a bundle that asks. Do not read it as dead code.
  get "tools/addon_states/:id/params", to: "tools/addon_params#show", as: :tools_addon_params

  # An addon reaching its sidecar. The manifest names which service; the host's env says where. A
  # manifest-supplied URL would be an SSRF primitive aimed at the internal network. One path, two
  # verbs: GET is #show, POST is #create; only the GET line names the helper.
  get  "tools/:key/service/:service/*path", to: "tools/addon_services#show",
       as: :tools_addon_service, format: false
  post "tools/:key/service/:service/*path", to: "tools/addon_services#create", format: false

  # An addon's saved states, as JSON: a bundle has no database access, so this is how it lists a
  # user's prior saves. Scoped by addon key and by current_user; the key scope is data scoping, not
  # a boundary between addons. current_user is what keeps one user's rows from another's.
  get "tools/:key/states", to: "tools/addon_states#index", as: :tools_addon_states

  # One saved state's revision history, newest first. Lazy by design, a second endpoint rather than
  # a key on the states list: inlined histories would bloat a gallery's first paint, and the list's
  # one-entry-per-design shape is the compatibility promise to published bundles (§14c).
  get "tools/:key/states/:id/revisions", to: "tools/addon_state_revisions#index",
      as: :tools_addon_state_revisions

  # One library file's bytes, for an addon whose manifest declares `library:read`. `format: false`
  # because a node_id is opaque: if one ever held a dot, Rails would slice it off as a format and the
  # lookup would silently 404.
  get "tools/:key/file/:node_id", to: "tools/addon_files#show", as: :tools_addon_file, format: false

  # `format: false` on the asset route stops Rails stripping ".js" from the path as a format segment.
  get  "tools/:key/asset/*path", to: "tools/addon_assets#show", as: :tools_addon_asset, format: false
  post "tools/:key",             to: "tools/addons#create"
  get  "tools/:key",             to: "tools/addons#show",  as: :tools_addon

  # A confirmed-account signup seam for the Rust integration tests. Mounted in any non-production env,
  # or in production only with the explicit ENABLE_TEST_SIGNUP flag (a self-hosted test box can run
  # as production); the controller re-checks the flag per request. Never set ENABLE_TEST_SIGNUP on
  # the real managed production.
  if ENV["ENABLE_TEST_SIGNUP"].present? || !Rails.env.production?
    post "v1/test/users", to: "v1/test_users#create"
  end

  # --- v1 API (device-token) ---
  # This app serves none of the sync protocol (§6): /v1/changes, /v1/tree, /v1/commit, /v1/chunks/*,
  # /v1/conflicts, /v1/locks, /v1/trash, /v1/nodes and /v1/share_links are not routed here; a device
  # syncs against the standalone sync server. What remains is this app's own: the maker layer, and
  # the device endpoints, host-owned because a device token is the API's only credential (§14j).
  #
  # The MCP door: POST carries one JSON-RPC message; GET and DELETE answer the transport spec's shapes
  # for a server with no session. Device-token authed like /v1, never the web session.
  post   "mcp", to: "mcp#create"
  get    "mcp", to: "mcp#show"
  delete "mcp", to: "mcp#destroy"
  namespace :v1 do
    # Device enrolment by login: email and password give a device token. No Bearer auth; the
    # credentials are the auth.
    post "devices/login", to: "devices/logins#create"
    # Add a device from an already-authenticated device (Bearer-authed).
    resources :devices, only: [ :create ]

    # Drawn twice, below: at /v1/<resource>, and again under /v1/maker for older clients.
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
