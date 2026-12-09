# Server-rendered web UI for the file library: list, upload, download, view, EDIT, delete.
#
# `#update` is the newest of those and the only one that writes bytes it was handed as a STRING
# rather than as an upload — the editor's Save (tinkerex#178). It is working-tree-only on every
# backend, which is a product rule rather than a capability one; its own header carries the
# argument.
#
# Architectural invariants (CLAUDE.md §2/§8/§15) — bytes NEVER flow through Rails:
#   - Upload: the BROWSER hashes the file (SHA-256, JS SubtleCrypto), asks us to begin a
#     commit (FileLayer#begin_upload → presigned PUT URLs for the MISSING chunks only — dedup
#     for free), PUTs the bytes straight to storage, then asks us to finalize the version.
#   - Download/view: FileLayer#download answers with a Delivery, and §15 holds wherever the
#     backend has a URL signer — chunk and s3 both hand back a Redirect and the browser fetches
#     from storage directly.
#
# §15 DOES NOT HOLD ON THE SHARE BACKEND, and that is a decision rather than a gap here: a
# mounted directory has nothing to presign, so Rails serves the file (spec §2 decision 6 /
# §9's deliberate departure, scoped to storage we do not own). It is `send_file`, so the bytes
# stream from the path and a 2GB file never lands on the Rails heap — and where an operator does
# front the app with a proxy, x_sendfile_header hands the file off without Rails touching it at
# all. Do not "fix" this back to a presign: there is no URL to sign.
#
# The web UI reuses the SAME two-phase machinery and per-user presign paths as the desktop
# client — FileLayer#begin_upload/#finalize_upload, the port verbs Task 8 put in front of
# Sync::Commit's own two-phase flow, which is what this controller named directly before Task 8
# and does not any longer (see Files::UploadsController) — so a web upload produces a
# valid content-addressed manifest + immutable version with correct refcounts. No second,
# bytes-through-Rails write path.
class FilesController < ApplicationController
  # FILES/SHOW'S PEERS, EACH A CONTROLLER OF ITS OWN (the REST refactor, 2026-12-09): the bytes
  # (Files::BlobsController), the embed and the inspector, the geometry and thumbnail polls, the scan,
  # the two-phase upload, rename and move, and history, revisions and restore, all under
  # app/controllers/files/. This controller keeps index, show, create, update and destroy.
  # WHICH VIEWER, AND THE BOARD IF THE FILE IS ONE — `#viewer_for`, the one answer the sessionless
  # public file page asks too (stage 4, S4-5; the zip half since F-S10-2). See
  # app/controllers/concerns/file_preview.rb; the three extension constants below are re-exposed,
  # not redefined.
  include FilePreview
  # WHAT THE VIEWER IS HANDED ON A MAKER'S PAGE — `#viewer_state_for`: the stat, `viewer_for`'s
  # three facts, the current thumbnail and the 3MF manifest, one value for files/_viewer
  # (2026-10-21). Maker-only, so it is a second concern rather than more of FilePreview, which a
  # visitor's page includes too; ModelsController's pane asks it as well. `#current_thumbnail`
  # lives there now, and Files::InspectorsController calls it.
  include FileViewer

  # ?move_conflict=<id> — the prompt an attach leaves behind when the auto-move into the project
  # folder hit a name collision. Rendered here and on the project page; an attach can come from
  # either, so the resolution lives in one concern rather than in two actions.
  include MoveConflicts

  # The batch loop (#write_batch, from #create) and the eager nudge (Task 11) —
  # #intake_project_folder, called from #create below and Files::UploadsController#update, with the
  # sentences that report both. Shared with Projects::UploadsController, the build-log entries' photo uploader,
  # which takes the loop and the sentences but not the nudge: its photos land at the library root,
  # which no project owns. The project page's own Upload has been the top bar's, into this
  # controller, since redesign slice 4. See ProjectFolderIntake's header for why a concern rather
  # than a second copy.
  include UploadBatch
  include ProjectFolderIntake

  # "Edit in <Addon>" for a file an addon produced — #addon_origins_for, called from #index and
  # #show below and shared with ProjectsController#show, whose attachment tiles carry the same
  # right-click menu. See the concern for why the Registry lookup is second and conditional.
  include AddonOrigins

  # THE UPLOAD BRANCH. Two flows, one per deployment, and BOTH refusals are honest: neither
  # deployment can do the other's flow.
  #
  #   port_writable: false (chunk) -> the two-phase presigned flow, Files::UploadsController. Bytes
  #     go browser -> storage, never through Rails (§15).
  #   port_writable: true (share, s3) -> #create: the bytes come up in one multipart POST and
  #     land on the port.
  #
  # begin/finalize (Files::UploadsController, which declares that gate) are gated on `syncable`
  # rather than on `!port_writable`, and the difference is
  # the whole reason port_writable is a stated capability instead of an inference: these two
  # actions do not need "the port refuses writes", they need the sync engine's two-phase commit
  # flow -- FileLayer#begin_upload/#finalize_upload (Task 8; Sync::Commit itself, underneath) --
  # which is what `syncable` names, and which is the same gate V1::CommitsController uses for the
  # same machinery, one layer closer to Sync::Commit than this controller now reaches. A backend
  # with neither flow (port_writable false, syncable false) would be told "yes, use the two-phase
  # flow" by the derived gate and a NotImplementedError from Share/S3's own refusing stubs (still
  # a 500, just from a different, honestly-named door); the stated gate tells it the truth instead.
  # `port_writable` still selects which form the UI renders -- that is its one job, and it is a
  # different question from this one.
  require_capability! :port_writable, only: :create,
                                      hint: "Upload through POST /files/begin_upload then " \
                                            "POST /files/finalize_upload -- the two-phase " \
                                            "presigned flow. Chunk mode accepts uploads; it " \
                                            "just does not take the bytes through Rails (§15)."

  # THE SHARED DEMO'S PER-FILE CAP (Tinkerex::Demo), on BOTH upload doors (Files::UploadsController
  # declares it for the other), after the capability gate above and before the door touches the
  # port. See DemoUploadCap#refuse_oversized_demo_upload!.
  include DemoUploadCap
  before_action :refuse_oversized_demo_upload!, only: :create

  # THE ALLOWLIST MOVED TO `FileDelivery` (stage 3, S3-4) — the public file route applies the same
  # policy, and a second copy of it is the one-condition-two-answers divergence §14a forbids. This
  # name stays because it is cited from OUTSIDE this file (s3_delivery_test.rb, the renderer
  # contract's raster list, docs/invariants/addons.md), and it is the SAME frozen array, not a
  # second definition that could drift.
  SAFE_INLINE_TYPES = FileDelivery::SAFE_INLINE_TYPES

  # THE THREE PREVIEW VOCABULARIES MOVED TO `FilePreview` (stage 4, S4-5) FOR A REASON THAT IS NOT
  # TIDINESS: `#preview_kind` names all three, constant lookup inside a MODULE METHOD is LEXICAL,
  # and left here they would resolve to `FilePreview::MEASURABLE_EXTS` and raise NameError the first
  # time a .lbrn2 page rendered. These names stay because they are cited from OUTSIDE this file —
  # FilesHelper#kicad?, Maker::GerberArchive, Maker::PublicProject, and three test suites — and each
  # is the SAME frozen array, never a second definition that could drift. `SAFE_INLINE_TYPES`
  # directly above makes the identical move for the identical reason;
  # architecture_invariants_test.rb asserts object IDENTITY on all four, so a re-literal here
  # cannot pass while `assert_equal` would have.
  MEASURABLE_EXTS = FilePreview::MEASURABLE_EXTS
  KICANVAS_EXTS   = FilePreview::KICANVAS_EXTS
  GERBER_EXTS     = FilePreview::GERBER_EXTS

  # THE PORT'S THREE ANSWERS — RecordNotFound/NotFound, FetchError, UnsupportedOperation — and
  # UNREACHABLE, mapped once for this controller and every Files::* door split out of it (§14a).
  # `FilesController::UNREACHABLE` still resolves through this include.
  include FileLayerRescues
  # The editability rule, the HTML sandbox frame and the save doors' error shape (#show, #update),
  # shared with Files::EmbedsController and Files::RestoresController. EDITABLE_MAX_BYTES lives there.
  include FileEditing
  # The attach control and the library path (#show), shared with Files::InspectorsController.
  include FileDetails
  # The type filter's whitelist (#index), shared with Files::ScansController#create. EXT_RE and
  # MAX_EXTS live there.
  include FileTypeFilter

  # GET /files — by default ONE folder's children (not the whole library), so the tree the backends
  # all build in `nodes.parent_node_id` is actually navigable instead of dumped flat.
  # `params[:folder]` is a parent node_id; absent/blank/invalid = the library root.
  #
  # `?ext=stl,3mf` IS THE ONE EXCEPTION, AND IT IS DELIBERATELY THE WHOLE LIBRARY, FLAT. "Show me
  # every .stl" is a question about the library, not about a folder, so that mode ignores
  # ?folder= outright rather than intersecting with it — and it is the only listing here with a
  # bound (FLAT_LIMIT), because a folder is self-limiting and a whole-library view is not.
  #
  # SCOPED BY parent_node_id, WHICH IS A node_id STRING, NOT the DB integer `id` — the same key
  # Node#children walks, and the same tree all three backends populate, so this filter is
  # backend-neutral (it never touches the port beyond the stat_all every row already needs).
  #
  # Size/content come from the PORT, not from Version — see #show, where the argument is made.
  # This action had the same bug in a second spelling: @versions_by_node came from
  # current_user.versions, which is empty on share and s3, so every Size cell was an em-dash.
  #
  # `stat_all`, NOT a loop over `stat`, and the difference was measured rather than assumed: the
  # loop cost one query per row on share/s3 and TWO on chunk (Node#current_version is a find_by,
  # not an association), which at 2000 nodes was 4000 queries and 527 ms of a 676 ms page — where
  # the Version-based code it replaced took 2 queries. Routing the views through the port was
  # correct and this is what it cost; the port answering the question the caller actually has
  # ("describe these N nodes") is what gives that back. See Chunk#stat_all. Folder scoping only
  # makes each page SMALLER — it does not replace stat_all, which is still the right shape for a
  # folder of 2000 children.
  #
  # The `select!` is the race, answered honestly: a node tombstoned between these two queries is
  # simply not listed. Looping `stat` raised NotFound there, and rescue_from turned one vanished
  # row into a 404 for the ENTIRE page. An absent key is stat_all's cross-backend contract
  # (test_contract_stat_all_omits_what_stat_raises_not_found_for), and this is what consumes it —
  # so `info` is never nil in the view.
  def index
    @view = resolve_view
    @sort, @dir = resolve_sort
    # Dot-prefixed entries are hidden unless asked for. Read BEFORE the two scopes below, which
    # both pass it, so one request cannot answer the question two ways across flat and folder mode
    # (§14a) — the same reason `.outside_repo_metadata` is on both.
    @show_hidden = resolve_hidden
    # VERSION STACKS (Shop manual spec §9): the account's default from Settings
    # (users.stack_versions, on unless the maker turned it off), the one answer for the Library and
    # Search (2026-11-24). The page has no switch of its own: the old box's cookie and `?stacks=`
    # are never read. Read before either scope, because a stacked folder pages its FIGURES, which
    # changes what the folder query selects.
    @stacking = current_user.stack_versions
    @stacks = Maker::VersionStacks::EMPTY
    # FLAT MODE. An extension filter is a question about the LIBRARY, not about a folder, so
    # ?folder= is ignored outright rather than intersected -- "show me every .stl" that quietly
    # meant "in this folder" would be the wrong answer to the only question the chips can ask.
    @exts = resolve_exts
    @q = resolve_query
    # A search is flat for the same reason a type filter is: it is a question about the whole
    # library, not about one folder (spec §9). With no types active the base scope is every live
    # node, folders included — finding "desk-lamp" the folder is as useful as finding its files.
    @flat = @exts.any? || @q.present?
    if @flat
      @folder = nil
      @crumbs = []
      # NO FOLDER, SO NOTHING TO ADOPT AND NOBODY TO NAME — set beside @folder/@crumbs so the view
      # never reads an undefined ivar in this branch (stage 4, S4-6). No folder, so no model strip.
      @folder_project = nil
      @folder_model = nil
      # `.outside_repo_metadata` ON THE SCOPE, NOT ON THE `.order` BELOW, so @match_count is taken
      # from the same query as the rows and the banner cannot claim a file the page never shows.
      # A `.git` row reaches THIS scope only as a file — a `gitdir:` pointer, since flat mode
      # filters kind: "file" — but the rule is the catalog's, not the folder view's, and one
      # condition must not have two answers across the two scopes (§14a).
      scope = (@exts.any? ? flat_ext_scope(@exts) : current_user.nodes.present).visible_entries(@show_hidden)
      # LOWER on both sides: SQLite's LIKE is case-insensitive for ASCII and Postgres's is not,
      # and this app runs on both (§14e). sanitize_sql_like makes % and _ literal -- BUT ONLY WITH
      # `ESCAPE '\'`, which is LIKE_EXT's rule below and is load-bearing here for the same reason:
      # SQLite has NO default escape character, so without it the backslash sanitize_sql_like
      # inserts is matched as a LITERAL backslash and the sanitising is a no-op on self-host.
      # Measured on this connection: '100%-done.txt' LIKE '%\%%' -> 0 (no name holds a backslash,
      # so a search for "%" finds NOTHING), and the same with ESCAPE '\' -> 1.
      scope = scope.where("LOWER(name) LIKE ? ESCAPE '\\'",
                          "%#{Node.sanitize_sql_like(@q.downcase)}%") if @q
      @match_count = scope.count
      # ORDERED BY THE USER'S SORT, NOT BY NAME, BECAUSE HERE THE ORDER *SELECTS* -- see
      # flat_order. This line used to be `.order(:name)`, and the LIMIT then took the alphabetical
      # head of the library while the page displayed it under whatever heading the user had
      # clicked.
      # flat_order's "type" ranking is a CASE over the active extensions and has nothing to rank
      # with none active, so a search without types sorts by name instead.
      sort_key = (@exts.empty? && @sort == "type") ? "name" : @sort
      @nodes = scope.order(flat_order(@exts, sort_key, @dir)).limit(FLAT_LIMIT).to_a
      @truncated = @match_count > FLAT_LIMIT
      # AMONG THE ROWS THIS PAGE HOLDS: a stack never crosses a folder, so a flat view's stacks are
      # each folder's own, and the page holds every member of every stack it can show (for_nodes
      # groups only the ids it is given). Past FLAT_LIMIT a member may sit beyond the cut, and the
      # stack is then the members this page has, which the truncation banner already owns up to.
      @stacks = Maker::VersionStacks.for_nodes(current_user, @nodes.select(&:file?).map(&:node_id)) if @stacking
    else
      @folder = current_folder
      @crumbs = folder_crumbs(@folder)
      # WHO, IF ANYONE, ALREADY CLAIMS THIS FOLDER (stage 4, S4-6). ONE query, constant in N, and
      # only on the folder view — the flat view is a question about the library and has no folder
      # to adopt. It buys two things at once: the menu offers "Open project X" instead of a verb
      # that would 302 straight back with "already a project", and the same row names the project
      # in that refusal if a stale page posts anyway.
      #
      # UNSCOPED ON STATUS, like every other reader of this claim (Maker::ProjectDiscovery#adoptable,
      # Maker::ModelIntake.claimed_folders): an ARCHIVED project still owns its folder, and a page
      # that pretended otherwise would offer to make a second project for it.
      #
      # THE COST IS NAMED RATHER THAN WAVED AT: this is the app's busiest page (§12.8 tracks its
      # render cost), and `folder_node_id` carries no index — but the scan is over the user's own
      # projects, of which the measured real library has nine. page_query_budget_test.rb's folder
      # view asserts constancy in N and now actually visits a folder, so a per-row version of this
      # could not hide.
      @folder_project = @folder && current_user.maker_projects.find_by(folder_node_id: @folder.node_id)
      # THE FOLDER'S 3D MODEL, IF IT IS ONE (structural redesign §5.4, slice 5): the model strip above
      # the files. Maker::ModelFolder is the strip's one definition. A project's claim wins, so a
      # claimed folder never asks. Constant in N, beside @folder_project's lookup and for the same
      # reason.
      @folder_model = (@folder && @folder_project.nil?) ? Maker::ModelFolder.model_in(current_user, @folder.node_id) : nil
      load_model_strip(@folder_model) if @folder_model
      # `.outside_repo_metadata` here for the same reason it is on the flat scope above, and on
      # the scope rather than the orders below so @child_count paginates what is actually shown.
      scope = current_user.nodes.present.where(parent_node_id: @folder&.node_id)
                          .visible_entries(@show_hidden)
      # PAGED ONLY UNDER THE NAME SORT — see #paged_folder? for why the other two cannot be.
      @paged = paged_folder?
      # THE WHOLE FOLDER'S STACKS, never one page's: a stack whose members straddle a page edge
      # would otherwise be two stacks on two pages. in_folder reads the same live, visible files
      # this scope lists, in two queries whatever the folder's size.
      @stacks = Maker::VersionStacks.in_folder(current_user, @folder&.node_id, show_hidden: @show_hidden) if @stacking
      # A PAGED FOLDER PAGES FIGURES (spec §9): every member but one leaves the query, so the count,
      # the page count and the OFFSET all count what the page draws. The one that stays is the
      # member the name order puts first, so the stack stands where its first member would have
      # and no page shifts under it; #stack_members_beyond_page loads the rest for the open stack.
      if @paged && @stacks.stacks.any?
        scope = scope.where.not(node_id: @stacks.stacks.flat_map { |s| s.node_ids - [ stack_anchor(s, @dir) ] })
      end
      if @paged
        @child_count = scope.count
        @pages = [ (@child_count / FOLDER_PAGE.to_f).ceil, 1 ].max
        @page = resolve_page(@pages)
        @nodes = scope.order(folder_page_order(@dir))
                      .offset((@page - 1) * FOLDER_PAGE).limit(FOLDER_PAGE).to_a
      else
        @nodes = scope.order(kind: :desc, name: :asc).to_a
        @pages = 1
        @page = 1
      end
      @truncated = false
    end
    # The top bar's Upload and New create here (FolderDestination). The VALIDATED folder: a stale
    # ?folder= renders the root's listing and must upload to the root it shows. Flat mode has no
    # folder, so it is the root too.
    use_folder_destination(@folder&.node_id, path: Array(@crumbs).map(&:name).join("/"), primary: true)
    # THE MEMBERS A PAGED FOLDER LEFT OUT OF ITS QUERY, for the stacks this page shows: ONE query,
    # and none at all when no stack stands on the page. Everything below asks about them with the
    # page's own rows, in the same one call each, so a stack costs no query per member.
    @stack_extra = stack_members_beyond_page
    @info_by_node = FileLayer.current.stat_all(current_user, node_ids: (@nodes + @stack_extra).map(&:node_id))
    @nodes.select! { |node| @info_by_node.key?(node.node_id) }
    @stack_extra.select! { |node| @info_by_node.key?(node.node_id) }
    # AFTER select!, so a node that vanished between the two queries is gone before it can be
    # given a sort position (and before sort_key asks @info_by_node for an mtime it does not
    # have); BEFORE the note/thumbnail loads, which only need the final list.
    #
    # FLAT MODE IS ALREADY SORTED, BY SQL, AND RE-SORTING IT HERE WOULD BE THE BUG IN MINIATURE.
    # There the ORDER BY is what the LIMIT selects with, so SQL is the authority; running a second
    # comparator over the slice would be safe only for as long as the two agreed exactly, forever,
    # including on ties. One authority per mode is cheaper than that promise -- and the promise
    # that DOES have to hold (the two mean the same thing) is pinned by a test that asks for the
    # same files both ways and compares the two orders.
    #
    # A PAGED FOLDER IS SORTED BY SQL, FOR THE SAME REASON FLAT MODE IS: once a LIMIT exists the
    # ORDER BY is what SELECTS the rows, so SQL is the authority and a second comparator over the
    # slice is redundant work at best.
    #
    # STATED HONESTLY, because it was mutation-checked and the obvious claim is too strong: leaving
    # the Ruby sort in place here does NOT currently break anything. folder_page_order reproduces
    # sort_key's order exactly, and sort_nodes is stable, so re-running it over an already-ordered
    # page is a no-op — removing this `|| @paged` keeps every test green. The reason to skip it is
    # that having two authorities agree by coincidence is precisely the arrangement that rots: the
    # danger is real and lives in folder_page_order (dropping its LOWER() DOES scatter rows across
    # page boundaries, and files_pagination_test.rb goes red when you do), so the invariant worth
    # keeping is "one order, expressed once", not "this line is load-bearing today".
    @nodes = sort_nodes(@nodes, @info_by_node, @sort, @dir) unless @flat || @paged
    # WHAT THE PAGE DRAWS, IN ORDER: a node id for a file or folder that stands alone, a Stack where
    # its first member stood (VersionStacks::Result#collapse). AFTER the sort, so a stack follows
    # the order the maker chose. A stack one of whose members vanished between the two reads
    # (no stat for it) is drawn as its surviving files, never as a stack with a hole in it.
    @node_by_id = (@nodes + @stack_extra).index_by(&:node_id)
    @figures = @stacks.collapse(@nodes.map(&:node_id)).flat_map do |figure|
      next [ figure ] unless figure.is_a?(Maker::VersionStacks::Stack)

      live = figure.node_ids.select { |id| @node_by_id.key?(id) }
      live.size == figure.size ? [ figure ] : live
    end
    # THE COUNTS THE TOOLBAR AND THE PAGER SAY: every item, and the figures they make. A paged
    # folder counted figures in SQL (the members left its query), so the items are those plus what
    # the stacks fold; a flat view counted every match.
    @figure_count, @item_count =
      if @flat then [ @match_count - @stacks.folded, @match_count ]
      elsif @paged then [ @child_count, @child_count + @stacks.folded ]
      else [ @figures.size, @nodes.size ]
      end
    # THE SELECTION (structural redesign §5.1): a FILE in THIS listing, or nothing. A stale, foreign,
    # folder or off-page id is ignored rather than an error — a shared link outlives its file. Asked
    # of the rows already in hand, AFTER select!, so it costs no query and can never name a node the
    # page does not render (files_selection_test.rb).
    requested = params[:selected].presence
    @selected = requested if requested && @node_by_id[requested]&.file?
    # Only the flat view needs it — a folder view already tells you where you are, and this is a
    # query the folder view would pay for and never read.
    @folder_paths = @flat ? folder_paths_for(@nodes) : {}
    # Note counts for the badge — one grouped query, never N+1.
    shown_ids = @node_by_id.keys
    @note_counts = current_user.maker_notes.where(node_id: shown_ids).group(:node_id).count
    # "Edit in <Addon>" for whichever of these files an addon produced. AFTER the select!/sort, so
    # it is asked about exactly the rows that will render, and — like @note_counts beside it — a
    # whole page at a time rather than per row (page_query_budget_test.rb asserts the constancy).
    # Both list and grid read it, so it is set here rather than in either branch above.
    @addon_origins = addon_origins_for(shown_ids)
    # Current-version, current-build thumbnails, plus a bounded backfill of the ones that have no
    # row yet. ONE call, and it is the same class the 3D models and Projects pages go through: this
    # controller held the only copy of both rules (the renderer-revision filter and the backfill),
    # which is exactly how those pages came to have neither. `@info_by_node` is passed in rather
    # than re-stat'd — on share a second stat_all is a filesystem stat per node, doubled.
    @thumb_by_node = Maker::Previews::ThumbnailMap.from_info(current_user, shown_ids,
                                                            @info_by_node, backfill: true)
    # The type filter's options — see #ext_facets. Library-wide in BOTH modes, deliberately: it is
    # the control for choosing a whole-library type view, so scoping it to the folder you happen to
    # be standing in would hide the types the filter exists to reach.
    @ext_facets = ext_facets
  end

  # GET /files/:node_id — view/preview a single file + metadata.
  #
  # THE PORT, NOT Version, AND THAT IS THE SAME FIX AS Files::BlobsController RATHER THAN SCOPE CREEP. `Version`
  # is a chunk-mode concept: on share and s3 `node.current_version` is nil, and a view that
  # branches on it renders Size "—", Current version "—" and "No content yet." for a file with
  # bytes on the user's NAS -- next to a Download button that now works. Each half is defensible
  # alone and the combination is incoherent, which is exactly why it had to be one task.
  #
  # FileInfo is backend-neutral by construction; being the one object every adapter must answer
  # with is the port's whole job.
  def show
    @node = current_user.nodes.present.find_by!(node_id: params[:id])
    # ONE ANSWER FOR THE VIEWER, ASKED BY THE MODEL PAGE'S PANE TOO (FileViewer, 2026-10-21): the stat,
    # FilePreview#viewer_for's kind and board, the current thumbnail and the 3MF manifest. `@kind` is
    # final from this line, before `@editable` reads it.
    @viewer = viewer_state_for(@node)
    @info = @viewer.info
    @kind = @viewer.kind
    @thumbnail = @viewer.thumbnail
    # ONE WALK, READ BY THE SURFACES THAT STILL NEED IT. It USED to read "editing appears exactly
    # where committing could"; since 2026-09-10 editing is WIDER than committing, so this answers
    # the commit box and the pending count below, and Maker::TextSave decides the pending git edit
    # from the same value. Still one walk — what changed is that `@editable` stopped reading it.
    @repo_root = Library::WorkingTree.new(current_user).root_for(@node)
    # `@repo_root.present?` WAS A TERM HERE AND IS GONE (2026-09-10). The editor refused anything
    # outside a working tree because git was the undo; the trade is now NAMED on the editor instead
    # — `shared/_no_history_note`, rendered by files/viewers/_code — which is the same choice the
    # project README door already made (docs/invariants/git-editing.md, "The Markdown exception").
    # `@repo_root` still decides whether a save records a pending git edit, and still does so BY
    # BEING NIL inside Maker::TextSave, so nothing here branches.
    @editable  = editable_here?(@node, @kind, @repo_root)
    # THE WAY INTO THE COMMIT BOX. Without these two the box is reachable only by typing its URL --
    # which is exactly what shipped on 2026-08-28 and was found by a person using the app, not by
    # the suite: every test navigates straight to repo_commit_path, so nothing was ever asked
    # whether a page LINKS there. `committable_here` is the capability, not a repo check: on a
    # backend without local_worktree the edit is still saved, it is just committed on the machine
    # that holds the repository.
    @committable_here = @repo_root.present? && FileLayer.current.capabilities.local_worktree?
    @pending_count = @repo_root && Maker::RepoEdit.pending_for(current_user, @repo_root.node_id).count
    @attached_projects, @projects = attach_choices_for(@node)
    @notes = current_user.maker_notes.where(node_id: @node.node_id).order(created_at: :desc).to_a
    @new_note = current_user.maker_notes.new(node_id: @node.node_id)
    # THE CONNECTED PANEL, BOTH DIRECTIONS IN ONE QUERY (stage 4, S4-8). `touching` is
    # `from_node_id = :n OR to_node_id = :n`; asking twice would be two queries for one panel, and
    # both halves are indexed (the unique index leads on from_node_id, a second index covers
    # to_node_id).
    links = current_user.maker_file_links.touching(@node.node_id).order(:created_at).to_a
    # LIVENESS IS ANSWERED HERE AND NEVER BY THE ROW (§14a). ONE `nodes.present` lookup over every
    # other end; a link whose partner is a tombstone has no entry and the four filter_maps drop it.
    # Maker::AttachmentReaper destroys those rows once the partner's undo window closes — hiding is
    # instant because hiding is reversible, destroying waits because it is not (Maker::DeadNodes).
    partners = current_user.nodes.present
                           .where(node_id: links.flat_map { |l| [ l.from_node_id, l.to_node_id ] }.uniq)
                           .index_by(&:node_id)
    # FOUR LISTS, ONE PER SENTENCE THE PANEL SAYS — resolved here rather than in the template,
    # because the direction rule (Maker::FileLink's KINDS comment) has one home and a view that
    # re-derived it could disagree with the door that wrote the row.
    @derived_from = pick_links(links, partners, "derived_from", :from) # this file's sources
    @derived      = pick_links(links, partners, "derived_from", :to)   # what came out of this file
    @photos       = pick_links(links, partners, "photo_of",     :to)   # pictures OF this file
    @depicts      = pick_links(links, partners, "photo_of",     :from) # what this picture shows
    # ONE ThumbnailMap FOR THE PHOTO CELLS, the shape projects/_photos already uses. `for`
    # backfills on a GET, bounded at BACKFILL_LIMIT — its documented door contract, not a new
    # liberty — and this list is at most the number of photos of one file.
    @link_thumbs = Maker::Previews::ThumbnailMap.for(current_user, @photos.map { |_l, n| n.node_id })
    # The same lookup #index makes for a whole page, asked about one node. Keyed by node_id either
    # way so the view reads it identically; a file no addon produced is simply an absent key.
    @addon_origins = addon_origins_for([ @node.node_id ])
    @move_conflict = move_conflict_prompt
    # ONE LibraryTree FOR THE PATH ROW AND THE RENDERED MARKDOWN'S LINKS: a single pluck of the
    # user's dirs, which both read in memory.
    tree = Maker::LibraryTree.new(current_user)
    @library_path = library_path_for(@node, tree)
    # A MARKDOWN FILE'S RENDERED VIEW (2026-11-02, the UX audit's D8): the source view fetches its
    # bytes in the browser, so rendering them is ONE port read here — of the file this page is about,
    # which §2/§14a allow on a GET: what they forbid is a pull of the CATALOG in a read path, and
    # this reads no metadata from the store at all. Maker::MarkdownFile caps it on the stat's size
    # and degrades to the source view on every failure. nil whenever the page shows no text viewer.
    if @kind == :text && @info&.content_token && Maker::FileAttachment.markdown?(@node.name)
      @markdown = Maker::MarkdownFile.for(user: current_user, node: @node, size: @info.size, tree:)
    end
    @html_frame_url = html_frame_url_for(@node, @info)
    # THE BREADCRUMB'S FOLDER CHAIN (structural redesign §5.3): the same `folder_crumbs` walk #index
    # makes — one find_by per ancestor, so it grows with DEPTH, never with the folder's size. Also
    # what lets ShellHelper#sidebar_current light a pinned ancestor on a file page. A file at the
    # library root has no parent, and `folder_crumbs(nil)` is [].
    parent = @node.parent_node_id &&
             current_user.nodes.present.find_by(node_id: @node.parent_node_id, kind: "dir")
    @crumbs = folder_crumbs(parent)
    # The top bar's Upload and New create beside this file (FolderDestination) — quietly: the
    # workspace's one action is the file, not an upload.
    use_folder_destination(parent&.node_id, path: @crumbs.map(&:name).join("/"))
  end

  # PATCH /files/:id — the editor's Save.
  #
  # ANY TEXT FILE, IN A REPOSITORY OR NOT (2026-09-10). This refused `root.nil?` until then, because
  # share and s3 are current-state only (§14a) and git was the only undo. The refusal was still one
  # condition with ONE answer on every backend, which is what §14a asks — and it protected a file
  # nobody could then write, the same argument the project README door already took
  # (docs/invariants/git-editing.md, "The Markdown exception"): a rule that protects a file that
  # cannot exist has protected nothing. So the trade is NAMED on the editor instead —
  # `shared/_no_history_note`, keyed on `capabilities.versioned?` — and the maker chooses with the
  # cost in front of them.
  #
  # `root` STAYS, AND STILL TRAVELS AS `repo_root_node_id:`. It is nil outside a repository and
  # unchanged inside one, and Maker::TextSave records a pending Maker::RepoEdit only when it is
  # present AND the backend holds the working tree — so a file inside a repository keeps every bit
  # of its behaviour and one outside gets none of it, with no branch anywhere in this door.
  #
  # THE TOKEN CHECK IS NOT OPTIMISTIC POLITENESS. `base_token` is the content_token the editor
  # loaded with; if the file has moved on, the maker edited it in vim meanwhile and a
  # last-write-wins save destroys that edit silently. 409, and nothing written.
  def update
    node = current_user.nodes.present.find_by!(node_id: params[:id])
    root = Library::WorkingTree.new(current_user).root_for(node)
    return render_save_error(:unprocessable_entity, "This file is too large to edit here.") unless editable?(node)
    unless editable_without_history?(node, root)
      # THE SERVER IS THE ENFORCER, not the hidden editor. A door that only withheld the control
      # would still accept a hand-rolled PATCH — the same shape §14e records for the size cap, whose
      # courteous half lives in the JS and whose real half lives on the line above.
      return render_save_error(:unprocessable_entity,
                               "This library keeps no history for this file, so it can only be " \
                               "edited here as Markdown or plain text.")
    end

    # THE SHARED SAVE (stage 4, S4-4). The stale check, the `replace: true` write that REUSES the
    # node, the pending git edit AND the preview re-enqueue (S4-3's rule: the picture of this file
    # is now wrong, and the save is where that is said) all live in Maker::TextSave, so the project
    # page's README door gets every one of them too. THIS door keeps its own two rules: the size
    # cap above (the SERVER is what enforces it — git-editing.md) and the FetchError → 503 below.
    # The UPLOAD doors share no save, but they share its re-enqueue: LibraryOutput.enqueue_preview,
    # the one stat-then-enqueue TextSave calls, is theirs too (F-S21-2).
    result = Maker::TextSave.call(user: current_user, node:, parent_node_id: node.parent_node_id,
                                  name: node.name, body: params[:content], base_token: params[:base_token],
                                  repo_root_node_id: root&.node_id)
    return render_save_error(result.status, result.error) unless result.ok

    render json: { ok: true, content_token: result.content_token }
  rescue FileLayer::FetchError
    render_save_error(:service_unavailable, UNREACHABLE)
  end

  # POST /files — the share/s3 upload: bytes up in one multipart POST, straight to the port.
  #
  # This is the flow §15 does not describe, on the deployments §15 was not aimed at: a mounted
  # directory has nothing to presign, so the bytes must pass through Rails to reach it (spec §2
  # decision 6). S3 could presign a PUT and one day should (spec §5.2, not this phase), which is
  # why the capability is `port_writable` and not `share?`.
  #
  # No FileLayer::Chunk path here, and no server-side chunk-and-commit either: Chunk#write raises
  # on purpose, the gate above is what makes that unreachable, and a second write path into the
  # chunk store would duplicate Sync::Commit, move bytes through Rails, and reach into the sync
  # engine (spec §10).
  def create
    uploads = Array(params.require(:file))
    # `multiple` MEANS `params[:file]` CAN BE AN ARRAY, and the JSON branch below cannot be: its
    # callers (importer_controller and measure_controller, through lib/chunk_upload's
    # uploadPortFile) each POST exactly one file and read back the one node_id they need to attach.
    # So the batch is an HTML-only widening; a multi-file POST asking for JSON is a caller error,
    # not a shape to invent a response for.
    if uploads.size > 1 && !request.format.html?
      return render(json: { error: "one file per JSON upload" }, status: :unprocessable_entity)
    end

    written, refused, errors = write_batch(uploads, parent_node_id: params[:parent_node_id])

    if written.empty?
      # ONE FILE REFUSED IS EXACTLY THE PRE-BATCH CONDITION, so it is answered by exactly the
      # pre-batch code: re-raise and let the class-level `rescue_from` render it — HTML redirect
      # with the message, JSON `{ error: … }` at 422. Absorbing it here instead sent the JSON door
      # a redirect, which `uploadPortFile` followed to an HTML page and reported as
      # "upload failed (406)" rather than "… already exists" (caught by the system leg).
      raise errors.first if uploads.size == 1 && errors.any?

      return redirect_back_or_to(files_path, alert: refused_sentence(refused))
    end

    info = written.last
    # ONE SWEEP FOR THE WHOLE BATCH, after every write: ProjectIntake.for_node sweeps the project
    # ROOT, so a single call files everything that just landed. Running it per file would sweep the
    # same folder N times and report only the last file's view of it.
    intake_result = intake_project_folder(info.node_id)

    # THE ONBOARDING WIZARD'S WAY BACK (2026-11-09): an upload from its Files step lands on its Done
    # step, single or batch, with the notice it would have had anyway. After the sweep, so Done lists
    # the files already filed. HTML only: the JSON door's callers read a node_id, never a redirect.
    if request.format.html? && (done = welcome_return_path(params[:parent_node_id]))
      notice = if uploads.size > 1 || refused.any?
        batch_upload_notice(written.map(&:name), intake_result, refused:)
      else
        project_intake_notice(intake_result, uploads.first.original_filename)
      end
      return redirect_to(done, notice:)
    end

    if uploads.size > 1 || refused.any?
      return redirect_back_or_to(files_path,
                                 notice: batch_upload_notice(written.map(&:name), intake_result, refused:))
    end

    upload = uploads.first
    # format.json for the importer (app/javascript/controllers/importer_controller.js via
    # lib/chunk_upload's uploadPortFile): it needs the new node_id to attach in the SAME request
    # that uploaded it. A followed redirect can't carry that back -- fetch() resolves to the
    # redirect TARGET's response, whose Location header is null, so parsing "the redirect" from
    # the client side was always dead code (caught in review, never landed working). Answering
    # JSON directly here is also what let this deployment's OWN 406 bug surface: #show has no
    # JSON responder, so a followed redirect carrying Accept: application/json 406'd on every
    # single port upload -- this format.json branch is what makes the request succeed WITHOUT
    # ever reaching #show.
    #
    # THE CONFLICT FACT (ProjectFolderIntake#left_unfiled_by_conflict?) IS THREADED INTO THIS JSON
    # BRANCH AS OF STAGE 4, S4-3, AND THIS COMMENT USED TO ARGUE THE OPPOSITE. Its argument was
    # sound and its precondition is gone: the omission was justified because `uploadPortFile`'s one
    # caller (importer_controller.js) always targets a MODEL's bundle folder, so
    # #intake_project_folder answered nil on this path regardless. Save-to-library (measure_
    # controller.js) targets the SOURCE FILE'S OWN parent, which is routinely a project folder —
    # so the sweep really can leave a save at the project root, and a caller with a readout really
    # can say so. The old comment's own instruction is what this follows: "#left_unfiled_by_conflict?
    # / #project_intake_notice already exist for it — wire it in here rather than reinventing the
    # check." ONE sentence, built by the concern, identical to the HTML branch's.
    respond_to do |format|
      format.html do
        redirect_to file_path(info.node_id), notice: project_intake_notice(intake_result, upload.original_filename)
      end
      format.json do
        render json: { node_id: info.node_id,
                       notice: project_intake_notice(intake_result, upload.original_filename) },
               status: :created
      end
    end
  end

  # DELETE /files/:id — remove the file from the library, however THIS deployment holds it.
  #
  # ONE DOOR since Stage 2. This branched on port_writable? -- a third of CLAUDE.md 14d's five
  # copies -- because the port refused delete in chunk mode: Chunk#delete now goes through the
  # sync engine itself (Sync::SubtreeDelete.call, under Chunk#delete), so every backend answers
  # this ONE call to FileLayer.current.delete, the same as mkdir/move before it.
  #
  # THE TOMBSTONE ALONE IS ONLY HALF A DELETE ON SHARE/S3, AND THE PORT IS WHAT HOLDS BOTH HALVES
  # TOGETHER. On share/s3 the bytes are a file on the user's NAS or an object in their bucket, and
  # a bare tombstone does not move them: the file stays exactly where it was, the next scan
  # observes it, and Reconciler#create_or_revive! revives the tombstone by storage_path. Share#delete
  # and S3#delete move the bytes to `.trash` FIRST and tombstone after, which is what makes that
  # revive unable to fire. On chunk, Sync::SubtreeDelete IS the whole delete: the bytes belong to
  # the sync engine and the (cascaded) tombstone is the whole truth.
  #
  # A DIRECTORY CASCADES ON EVERY BACKEND SINCE 2026-09-10, by three different mechanisms and one
  # rule: the tombstone reaches the whole subtree or it reaches nothing. chunk_remote leaves it to
  # the sync server's SubtreeDelete under one lock; share renames the directory into `.trash` in one
  # atomic call and tombstones the subtree itself; s3 copies and deletes per object, capped, and
  # writes the catalog only once the bucket agrees. `dir_deletable` gated this until all three could
  # do it and was retired with the last refusal — a capability that varies on nothing is a lie about
  # the shape of the port (§14a).
  #
  # WHAT MUST NEVER HAPPEN IS A PER-NODE TOMBSTONE STANDING IN FOR A CASCADE. It orphans every
  # descendant: their bytes have moved somewhere the scan refuses to look, so nothing can pair them,
  # and the mass-deletion guard then refuses that scan and every scan after it.
  #
  # IT LANDS WHERE THE MAKER DELETED FROM (UX audit B6, 2026-11-02), never at the library root — see
  # #delete_landing — and the notice says where the file went, because Trash is where it comes back
  # from.
  def destroy
    node = current_user.nodes.find_by!(node_id: params[:id])
    FileLayer.current.delete(current_user, node_id: node.node_id)
    # The notice carries the one click that reaches the file again (UX audit B6): Trash is where
    # a delete can be undone, so the toast says so and links it (layouts/_flash renders the link).
    flash[:notice_link] = { "label" => "Open Trash", "href" => trash_index_path }
    redirect_to delete_landing(node), notice: "Deleted #{node.name}. It is in Trash."
  rescue FileLayer::UnsupportedOperation
    # THE PORT REFUSED BEFORE IT ACTED — every adapter's delete refusal is raised ahead of the first
    # move (s3's object cap and copy cap, the sync server's 409) — so the node is still where it was
    # and the maker goes back to the page they pressed Delete on. The sentence says the one thing
    # that is true of every refusal: nothing was deleted (UX audit D10).
    hint = node.dir? ? " A folder holding a great many files may need some of them deleted first." : ""
    redirect_to helpers.back_target_path(default: files_path(folder: node.parent_node_id)),
                alert: "#{node.name} couldn't be moved to Trash, and nothing was deleted.#{hint}"
  end

  private

  # The live partner nodes of `links` for one kind, where `@node` is the named END of the pair.
  # `end_` is :from when @node is the link's from_node_id (so the partner is its `to`), and :to
  # when it is the to_node_id. Nothing here queries — `partners` is the one lookup #show made, so
  # the panel costs ONE link query and ONE node query however many links a file has.
  def pick_links(links, partners, kind, end_)
    mine, theirs = end_ == :from ? %i[from_node_id to_node_id] : %i[to_node_id from_node_id]
    links.filter_map { |l|
      partners[l.public_send(theirs)] && [ l, partners[l.public_send(theirs)] ] if
        l.kind == kind && l.public_send(mine) == @node.node_id
    }
  end

  # List or grid. An explicit `?view=` wins and is remembered in a cookie (so it persists as the
  # user navigates folders); otherwise the last remembered choice; otherwise `list`. Only the two
  # known values are ever honored — a junk `?view=` or a tampered cookie falls back to the default
  # rather than reaching the view as an arbitrary string.
  VIEWS = %w[list grid].freeze
  DEFAULT_VIEW = "list".freeze

  def resolve_view
    requested = params[:view].presence
    if VIEWS.include?(requested)
      cookies[:files_view] = { value: requested, expires: 1.year }
      return requested
    end
    saved = cookies[:files_view]
    VIEWS.include?(saved) ? saved : DEFAULT_VIEW
  end

  # Whether dot-prefixed entries are shown. THE SAME WHITELIST-AND-COOKIE IDIOM AS resolve_view,
  # and a cookie for a reason a param cannot cover: the choice has to survive clicking INTO a
  # folder, and folder links are plain `files_path(folder: …)` in the breadcrumb, the list's folder
  # rows and the grid's folder cards. Threading `hidden` through every one of them is the shape
  # that goes stale the first time somebody adds another link — which is exactly why `view` and
  # `sort` are cookies rather than members of `files_query_base`.
  #
  # `requested == "1"` IS WHAT MAKES THE CONTROL TWO-WAY, and it is the line to leave alone. The
  # "Hide" link emits `?hidden=0`, which is `present?` — so the first draft of this, a bare
  # `@show_hidden = params[:hidden].present?`, read that as SHOW and the toggle could turn dot-files
  # on and never off again. Pinned by files_git_marker_test's `?hidden=0` case.
  #
  # THE WHITELIST IS THE SMALLER CLAIM AND IS DESCRIBED HONESTLY: it bounds what can be WRITTEN
  # into the cookie, so a hand-edited `?hidden=banana` does not persist junk for a year. It is not
  # what makes `?hidden=0` behave — swapping it for `present?` leaves every behaviour here
  # unchanged (mutation-checked; nothing went red), so it earns a sentence, not a warning.
  HIDDEN_VALUES = %w[0 1].freeze

  def resolve_hidden
    requested = params[:hidden].presence
    if HIDDEN_VALUES.include?(requested)
      cookies[:files_hidden] = { value: requested, expires: 1.year }
      return requested == "1"
    end
    cookies[:files_hidden] == "1"
  end

  # THE MEMBER OF A STACK THAT STANDS IN A PAGED FOLDER'S QUERY: the one folder_page_order puts
  # first, by the same two keys (LOWER(name), then name), so the stack takes its first member's
  # place on the page.
  def stack_anchor(stack, dir)
    names = stack.members.sort_by { |m| [ m.name.downcase, m.name ] }
    (dir == "desc" ? names.last : names.first).node_id
  end

  # The members of the stacks standing on this page that the page's own query did not load (a
  # paged folder keeps one member per stack, #index). Live nodes, ONE query; none without a stack.
  def stack_members_beyond_page
    on_page = @nodes.to_set(&:node_id)
    missing = @stacks.stacks.select { |s| s.node_ids.any? { |id| on_page.include?(id) } }
                     .flat_map(&:node_ids).reject { |id| on_page.include?(id) }
    missing.empty? ? [] : current_user.nodes.present.where(node_id: missing).to_a
  end

  # Sort key + direction. THE SAME WHITELIST IDIOM AS resolve_view, and for the same reason: an
  # unknown `?sort=` or a tampered cookie must fall back to the default rather than reach the
  # sorter as an arbitrary string. Stored as one "key:dir" cookie value, so the choice survives
  # navigation exactly as the list/grid choice does.
  #
  # `?dir=` alone (no `?sort=`) is ignored, matching resolve_view: a direction with nothing to
  # direct is not a choice. Both selects in the grid's sort form submit together, and every header
  # link carries both, so nothing in the UI can produce that shape.
  SORTS = %w[name type modified].freeze
  DEFAULT_SORT = "name".freeze
  DIRS = %w[asc desc].freeze

  # Rows per folder page. The folder view had NO bound at all — flat mode was capped at FLAT_LIMIT
  # because "a folder is self-limiting and a whole-library view is not", which is true of a tidy
  # library and false of a NAS directory with ten thousand children: measured at 2000 children the
  # page is 225–307 ms of which 175–278 ms is ERB, on 5 queries and ~0 ms of database, so the cost
  # is per-ROW rendering and the only fix is to render fewer rows. 250 keeps a page comfortably
  # under 40 ms of that render while still being a screenful for anyone paging by hand.
  #
  # A CAP WOULD HAVE BEEN WRONG HERE even though it is right for flat mode: a truncated SEARCH is
  # "your top matches", but a truncated FOLDER hides children in the app's primary navigation
  # surface, with no way to reach them. Paging bounds the render without hiding anything.
  FOLDER_PAGE = 250
  DEFAULT_DIR = "asc".freeze

  def resolve_sort
    requested = params[:sort].presence
    if SORTS.include?(requested)
      dir = DIRS.include?(params[:dir]) ? params[:dir] : DEFAULT_DIR
      cookies[:files_sort] = { value: "#{requested}:#{dir}", expires: 1.year }
      return [ requested, dir ]
    end
    key, dir = cookies[:files_sort].to_s.split(":")
    return [ key, dir ] if SORTS.include?(key) && DIRS.include?(dir)

    [ DEFAULT_SORT, DEFAULT_DIR ]
  end

  # IN RUBY, NOT IN SQL, AND THAT IS A DECISION (spec §5.2). "type" means the file's EXTENSION,
  # and there is no expression for it portable across SQLite (self-host) and Postgres (managed) --
  # substr/instr vs substring/position. The alternative, a denormalized `ext` column on `nodes`,
  # would have to be populated by Sync::Commit and Sync::Mutation: writing to the sync layer to
  # serve a web view, which is the maker/file-layer split's §10 tripwire. So all three keys sort
  # the same way, uniformly, and none is more exact than another. The cost is the shape this
  # action already has (it loads the folder with .to_a and select!s in memory).
  #
  # Ruby's sort is NOT STABLE, so the comparator carries the input index as an explicit last
  # resort -- without it, equal keys (two .stl files, two nodes with the same mtime) shuffle
  # between page loads. The input order is the query's `name: :asc`, so equal keys stay
  # alphabetical.
  #
  # THE TIEBREAK RUNS ASCENDING IN BOTH DIRECTIONS, and that is a deliberate difference from the
  # `sort ascending then reverse!` this used to be. Reversing flips the ties too, so "sort by Type
  # descending" reordered files *within* one extension for no reason the user asked for -- and it
  # made the folder view disagree with the flat view, whose SQL breaks ties ascending (flat_order).
  # Negating the comparison instead reverses only what the user chose to reverse.
  #
  # Directories stay grouped AFTER files. `partition` rather than a second sort: it is O(n) and
  # stable by construction, where the sort it replaced was stable only because it hand-carried an
  # index. SYMLINKS GROUP WITH FILES here, deliberately -- this pass asks only "is it a directory",
  # and a symlink is not one, so it belongs in the file block rather than above every real file
  # (which is where the `kind: :desc` ordering this replaced put it, purely because "symlink" >
  # "file" alphabetically -- an accident of a column, not a design). WHERE IT SITS INSIDE THAT
  # BLOCK IS sort_key's ANSWER, AND IT IS "WITH THE OTHER SYMLINKS", NOT "WITH THE EXTENSION IT IS
  # NAMED AFTER" -- see the type branch there. The two are separate questions and an earlier
  # reading of this paragraph ("they are usually symlinks TO files") was used to answer both.
  def sort_nodes(nodes, info, key, dir)
    sign = (dir == "desc") ? -1 : 1
    ordered = nodes.each_with_index.sort { |(a, ai), (b, bi)|
      ((sort_key(a, info, key) <=> sort_key(b, info, key)) * sign).nonzero? || (ai <=> bi)
    }.map(&:first)
    files, dirs = ordered.partition { |node| !node.dir? }
    files + dirs
  end

  # One key per node, and every branch must answer the SAME Ruby type for a given key or the
  # comparison raises: a nil mtime (a directory, an un-stat'd row) becomes 0, not nil.
  #
  # "type" IS THE Type COLUMN'S OWN LABEL, DOWNCASED -- the extension for a file, and the literal
  # "symlink" for a symlink, which is what FilesHelper#file_type_label renders in the cell. That
  # helper states the agreement as an invariant ("MUST AGREE WITH WHAT THE 'Type' HEADER SORTS BY")
  # and this is the half that holds it up.
  #
  # A SYMLINK IS ITS OWN TYPE, NOT THE EXTENSION IT HAPPENS TO END IN, and keying it on the
  # extension CONTRADICTED the column two lines below the invariant. Reproduced with aaa.stl,
  # bbb.stl, ccc.3mf and a symlink mid.stl: `?sort=type&dir=asc` rendered Type cells reading
  # ["3MF", "Symlink", "STL", "STL"] -- a row labelled Symlink sitting inside the STL block, under
  # a header claiming to sort by exactly what the cells show. `symlink` is a first-class
  # Node::KIND that git-on-mount depends on, so this is a real row, not a curiosity.
  #
  # THE LITERAL "symlink", NOT A SENTINEL THAT SORTS FIRST OR LAST: the group then lands where the
  # word "Symlink" falls among the other labels, which is what someone reading the column expects,
  # and it needs no rule about which end symlinks belong at. (The `kind: :desc` ordering the
  # grouping pass replaced put them first, above every real file, purely because "symlink" sorts
  # after "file" -- an accident of a different column, which is why an explicit end would be one
  # too.)
  #
  # GROUPING WITH FILES RATHER THAN FOLDERS IS A DIFFERENT QUESTION, still answered the same way in
  # sort_nodes' partition: a symlink is not a directory. Its own type key decides where it sits
  # INSIDE the file block.
  #
  # Two cases where the key and the label part company, both left alone deliberately: an
  # extension-less file keeps the EMPTY key while its cell shows an em-dash (so it sorts with the
  # other no-type files at whichever end "" falls, rather than at whichever end "—" falls -- both
  # group, and "" is the one already shipped), and a DIRECTORY is keyed on its extname, which is
  # read only for dir-against-dir order since sort_nodes partitions them out afterwards.
  # ONLY THE NAME SORT PAGES, AND THE OTHER TWO ARE NOT AN OVERSIGHT.
  #
  # Paging means SQL chooses the rows, so SQL has to be able to express the display order. Of the
  # three sorts only `name` maps to a column:
  #   - `type` is COMPUTED — File.extname(...).downcase minus the dot, except a symlink, which
  #     keys on the literal "symlink". FilesHelper states the agreement between that key and the
  #     rendered Type cell as an invariant, and reproducing it in SQL means reproducing it twice
  #     (SQLite and Postgres) and keeping all three in step forever.
  #   - `modified` reads the PORT's mtime out of @info_by_node, not `nodes.mtime`. Those are
  #     different authorities by design — the whole reason stat_all exists — and quietly swapping
  #     one for the other in an ORDER BY would change what "Modified" means, per backend, with
  #     nothing to say so.
  # So those two keep today's full-folder load. The ceiling is therefore fixed for the DEFAULT
  # view and still open for a user who has clicked Type or Modified; that is a deliberate,
  # stated limit, not a claim to have bounded the page in general.
  def paged_folder? = @sort == DEFAULT_SORT

  # The display order, IN SQL, for the name sort — it must match what sort_nodes would have
  # produced or paging drops and duplicates rows across page boundaries.
  #
  # Three parts, each mirroring one line of the Ruby it replaces: directories LAST (sort_nodes ends
  # `files + dirs`, and a symlink counts as a file there, so the test is `kind = 'dir'`, not a
  # three-way order); then the name, CASE-INSENSITIVELY, because sort_key downcases; then `name`
  # itself as a deterministic tie-break so two names differing only in case cannot swap places
  # between two requests and shuffle a row across a page edge.
  #
  # Arel, not string interpolation: `dir` is user input off the query string. It is already
  # constrained to DIRS by resolve_sort, so this is defence in depth rather than the only guard —
  # but an ORDER BY built by interpolating a param is exactly the shape Brakeman flags and the
  # shape that is one refactor away from being unguarded.
  def folder_page_order(dir)
    nodes = Node.arel_table
    descending = dir == "desc"
    name_key = Arel::Nodes::NamedFunction.new("LOWER", [ nodes[:name] ])
    [
      Arel::Nodes::Grouping.new(nodes[:kind].eq("dir")).asc,
      descending ? name_key.desc : name_key.asc,
      descending ? nodes[:name].desc : nodes[:name].asc
    ]
  end

  # Clamped, never trusted: a page number out of range must land on a real page rather than an
  # empty one, so `?page=999` on a two-page folder shows page 2 and `?page=0`/garbage shows page 1.
  # An out-of-range page rendering blank is how a paged list gets reported as "my files vanished".
  # `to_s` FIRST (tinkerex#290): Rack hands `?page[]=2` over as an Array and `?page[a]=2` as
  # Parameters, and `to_i` on either is a NoMethodError — a 500 for a hand-edited URL. The same
  # shape Public::UsersController#requested_page fixed for the anonymous page in PR #342.
  def resolve_page(pages)
    params[:page].to_s.to_i.clamp(1, pages)
  end

  def sort_key(node, info, key)
    case key
    when "type"     then node.symlink? ? "symlink" : File.extname(node.name).downcase.delete(".")
    when "modified" then info[node.node_id]&.mtime || 0
    else                 node.name.downcase
    end
  end

  # Query params every in-page link must carry so sorting never drops the user's folder or filter.
  # `view` is deliberately absent: it is cookie-persisted, so a link that pinned it would freeze a
  # choice the user can still change from the toggle -- and `sort`/`dir` are absent for the same
  # reason, except on the header links and the grid form, which are the controls that SET them.
  #
  # `folder` and `ext` are never both present: flat mode NILs @folder (see #index), so this is one
  # key or the other, never an intersection the rest of the page would have to make sense of.
  #
  # `selected` RIDES ALONG (structural redesign §5.1), so re-sorting or switching view keeps the
  # inspector open on the same file. It is the VALIDATED @selected, never params[:selected] — an id
  # #index ignored must not be echoed into every link on the page.
  helper_method :files_query_base
  def files_query_base
    { folder: @folder&.node_id, ext: @exts.presence&.join(","), q: @q, selected: @selected }.compact
  end

  # A ROW'S OR CARD'S "Details" (UX audit D2, 2026-11-02): THIS listing with that file selected, so
  # #index renders the panel open whether or not JavaScript runs. `page` rides along on a paged
  # folder, because @selected is honoured only for a file in the rows this request renders — the
  # pager links carry it explicitly for the same reason, and files_query_base deliberately does not.
  helper_method :details_path_for
  def details_path_for(node_id)
    files_path(files_query_base.merge(selected: node_id, page: (@page if @paged && @page > 1)).compact)
  end

  # The one bound this page has ever had. The folder view is still unbounded (a folder is
  # self-limiting; a whole-library type view is not), and the truncation is ANNOUNCED -- a silent
  # cut reads as "that's all your STLs", which is the same class of lie as a paginated listing
  # mistaken for a snapshot. Pagination is the follow-up if a real library hits this.
  FLAT_LIMIT = 2000

  # The library search (spec §9). Stripped and bounded; blank is nil so `if @q` reads as "a search
  # is active". 80 characters is longer than any name the list shows without an ellipsis, and it
  # bounds the LIKE the same way EXT_RE bounds the type filter's.
  QUERY_MAX = 80

  def resolve_query
    params[:q].to_s.strip.first(QUERY_MAX).presence
  end

  # EVERY EXTENSION THE USER'S LIBRARY ACTUALLY HOLDS, with how many files carry it:
  # { "stl" => 42, "lbrn2" => 17, ... }. This is what the type filter offers.
  #
  # THE CONTROL IT REPLACED LISTED THE VOCABULARY, NOT THE LIBRARY. `FilesHelper::EXT_FAMILIES`
  # is derived from `ROLE_BY_EXT`, so the chip row offered `.sldasm`, `.ngc` and `.fcstd` to
  # someone who has never owned one, in a wall of ~35 chips, while a `.kicad`-shaped extension the
  # user really did have appeared nowhere and had to be typed into a free-text box beside it. A
  # dropdown built from this hash has the opposite property in both directions: everything offered
  # exists, and everything that exists is offered.
  #
  # IN RUBY, AND §5.2 IS WHY: there is no expression for "the file's extension" portable across
  # SQLite and Postgres (substr/instr vs substring/position), and a denormalised `ext` column would
  # have to be written by Sync::Commit and Sync::Mutation — the maker/file-layer §10 tripwire, to
  # serve a filter. So this is ONE query returning N short strings, tallied here.
  #
  # THE COST IS UNBOUNDED IN N, stated because it is a real property of this page rather than a
  # hypothetical. MEASURED on this box (SQLite, one user, 13 extensions):
  #
  #     20,000 files -> 14.4 ms total, of which 3.1 ms is the query
  #    100,000 files -> 86.2 ms total, of which 11.3 ms is the query
  #
  # So the database is not the cost — the per-row `File.extname` in Ruby is, ~7/8ths of it. For
  # scale, the same page already spends 175-278 ms of ERB rendering 2000 rows (see FOLDER_PAGE),
  # which is why this is not cached: a cache would add a second query and a staleness window to
  # shave a tenth of what the render costs. It is ONE query whatever N is, which is the property
  # page_query_budget_test.rb actually asserts. A library big enough for the milliseconds to matter
  # will have hit CLAUDE.md §12 item 8 (the render cost) long before it notices this.
  #
  # FILTERED BY EXT_RE, so the options can only ever be extensions #resolve_exts will accept. A
  # `.tar.gz` or a name ending in a 30-character suffix is simply not offered, rather than
  # rendering an option that links and silently does nothing — the exact defect `ext_slots_left?`
  # exists to prevent one control over.
  def ext_facets
    current_user.nodes.present.where(kind: "file").pluck(:name)
                .each_with_object(Hash.new(0)) do |name, tally|
      ext = File.extname(name.to_s).downcase.delete(".")
      tally[ext] += 1 if ext.match?(EXT_RE)
    end
  end

  # Every live file in the library whose name ends in one of `exts`. THE MATCH IS
  # `Node.with_extension`'s, shared with the Laser, CNC and Design places (Files::PlacesController)
  # since 2026-12-08, so the type filter and a place can never disagree about what "ends in .dxf"
  # means. The scope carries the whole argument, the symlink decision and `ESCAPE '\'` included.
  def flat_ext_scope(exts) = current_user.nodes.present.with_extension(exts)

  # The WHERE above and the ORDER BY below must agree about what "ends in .stl" means, so both read
  # Node's one clause and one pattern -- if they ever drifted, the CASE would rank a row the WHERE
  # had admitted on different grounds, which is a wrong sort with no error anywhere.
  LIKE_EXT = Node::LIKE_EXT

  def like_pattern(ext) = Node.like_ext_pattern(ext)

  # THE PAGE'S ORDER BY, IN SQL, AND IN FLAT MODE THAT IS NOT AN OPTIMISATION -- IT IS THE
  # SELECTION. `LIMIT` takes rows in whatever order the query is already in, so ordering by name
  # and then re-sorting the slice in Ruby hands the user the alphabetical head of their library
  # under a banner that says "the first N". Measured before the fix: 30 .stl files, FLAT_LIMIT 5,
  # `?ext=stl&sort=modified&dir=asc` rendered the five NEWEST and called them the first five.
  #
  # §5.2 STILL HOLDS; THIS IS NOT A CONTRADICTION OF IT. That decision says there is no expression
  # for "the file's extension" portable across SQLite and Postgres, and there still isn't. Flat
  # mode does not need one: it already knows every extension a matching row can have (`exts`, at
  # most MAX_EXTS of them), so ranking them is a CASE over the same patterns the WHERE uses --
  # ordinary ANSI SQL. The folder view has no such list (its extensions are whatever is on disk),
  # which is why it still sorts in Ruby and sort_nodes stays the one comparator there.
  def flat_order(exts, key, dir)
    direction = (dir == "desc") ? "DESC" : "ASC"
    # `name` then `node_id`, always, and both ASCENDING whichever way the key runs.
    #
    # BARE `name`, NOT `LOWER(name)`, AND ONLY BECAUSE THAT IS WHAT THE FOLDER VIEW ALREADY DOES.
    # Its query is `order(kind: :desc, name: :asc)` and sort_nodes breaks ties by that input order,
    # so matching it verbatim is what makes the two views agree about ties on whichever database
    # is underneath -- binary on SQLite, locale-collated on Postgres, but the SAME on both sides of
    # the comparison. A case-insensitive tie order would read better; it would also have to change
    # the folder view in the same commit, and this one is not that.
    #
    # `node_id` last is what makes the order TOTAL: names repeat across folders, so `order(:name)`
    # alone -- which is what this replaced -- left the row that lands on the truncation boundary up
    # to the query planner.
    tail = "name ASC, node_id ASC"
    sql, *args =
      case key
      when "modified"
        # COALESCE, because a NULL mtime sorts FIRST on SQLite and LAST on Postgres -- the very
        # split §5.2 is about. sort_key reads a nil mtime as 0; this is the same reading.
        [ "COALESCE(mtime, 0) #{direction}, #{tail}" ]
      when "type"
        ranked = exts.sort
        whens = ranked.each_with_index.map { |_, i| "WHEN #{LIKE_EXT} THEN #{i}" }
        # The ELSE is unreachable -- every row here matched one of these same patterns in the
        # WHERE -- but it must be written anyway: a CASE with no ELSE yields NULL, and NULL
        # ordering is the SQLite/Postgres split a third time.
        [ "CASE #{whens.join(' ')} ELSE #{ranked.size} END #{direction}, #{tail}",
          *ranked.map { |e| like_pattern(e) } ]
      else
        # LOWER, not bare `name`: sort_key downcases, and a binary ORDER BY files "Bracket.stl"
        # before "apple.stl". Matching it is what lets the two views agree.
        [ "LOWER(name) #{direction}, #{tail}" ]
      end
    Arel.sql(ActiveRecord::Base.sanitize_sql_array([ sql, *args ]))
  end

  # node_id -> "cad/sub" for the flat view's Folder column, because a flat list of 200 STLs with no
  # location is unnavigable. ONE query for the user's dirs (a library has few, even with a great
  # many files), assembled in Ruby -- never a parent walk per row, which is the shape this page
  # can least afford: its row count is the size of the library, not the size of a folder.
  #
  # THE ANCESTRY WALK IS Maker::LibraryTree'S, NOT A THIRD COPY. This page used to carry its own
  # cycle guard -- an "…" written into the cache before recursing -- and folder_crumbs still
  # carries a `visited` Set for the same reason, but a marker is a GUARD, not an ANSWER: it
  # terminated the recursion and then rendered a literal ellipsis into the middle of the path as
  # where the user's file lives. `path_for` answers nil for any unresolvable chain (cycle,
  # tombstoned or missing ancestor), and _list.html.erb already renders nil as "Library" while the
  # folder link goes to node.parent_node_id either way, so navigation is untouched and the label
  # stops claiming a folder that is not there. Same one query; only the flat view calls this.
  def folder_paths_for(nodes)
    tree = Maker::LibraryTree.new(current_user)
    nodes.to_h { |n| [ n.node_id, tree.path_for(n.parent_node_id) ] }
  end

  # What the strip shows beyond the row itself: the cover (only when its node is live — the cover is a
  # raw column nothing validates, and a dead one would spin forever, the case models/_hero_poster
  # guards), the print log, the composer's choices, and its projects row
  # (Maker::ModelProjectChoices — constant too). None grows with the folder or the model: one
  # liveness check, one node's thumbnail, the print log in one query, and the composer's two plucks.
  def load_model_strip(model)
    cover = model.cover_node_id
    @strip_cover_live = cover.present? && current_user.nodes.present.exists?(node_id: cover, kind: "file")
    @strip_covers = Maker::Previews::ThumbnailMap.for(current_user, @strip_cover_live ? [ cover ] : [])
    @strip_print_runs = model.print_runs.reorder(printed_on: :desc, id: :desc).to_a
    @strip_printers, @strip_materials = Maker::PrintRun.composer_choices(current_user)
    @strip_projects = Maker::ModelProjectChoices.for(current_user, model)
  end

  # `params[:folder]` is USER INPUT in a URL. Accept it ONLY when it names a `dir` the
  # current_user owns and has not deleted; anything else — absent, blank, a file, a foreign or
  # nonexistent id — falls back to the library root (nil). `find_by` returns nil rather than
  # raising, so a bogus id renders root instead of a 500, and the `current_user.nodes` scope is
  # what makes a foreign id un-findable rather than a leak. The whole tree lives under one user,
  # so there is nothing to escape into once the lookup is user-scoped.
  def current_folder
    id = params[:folder].presence
    return nil if id.nil?

    current_user.nodes.present.find_by(node_id: id, kind: "dir")
  end

  # The path from the library root down to `folder`, root-most first, for the breadcrumb. Walks
  # up parent_node_id — the SAME string key #index scopes on — re-scoping every hop to
  # current_user so a foreign or broken parent stops the walk (it resolves to nil) rather than
  # leaking a node or the loop running off the user's tree. A `visited` set stops a cycle a
  # corrupt row could introduce from spinning forever. `folder` nil (root) yields [].
  def folder_crumbs(folder)
    crumbs = []
    visited = Set.new
    node = folder
    while node && visited.add?(node.node_id)
      crumbs.unshift(node)
      node = node.parent_node_id &&
             current_user.nodes.present.find_by(node_id: node.parent_node_id, kind: "dir")
    end
    crumbs
  end

  # WHERE THE WIZARD'S UPLOAD GOES BACK TO, or nil for every other upload. `return_to` IS AN
  # ALLOWLISTED FLAG NAMING A TRACK, NEVER A URL (FileRenaming#rename_move_landing's rule), and the project
  # is found from the folder the bytes went into, so the flag on an upload anywhere else changes
  # nothing. layouts/_topbar_upload renders it, on Welcome::FilesController#show alone.
  WELCOME_RETURNS = { "welcome_files" => "files", "welcome_models" => "models" }.freeze

  def welcome_return_path(parent_node_id)
    track = WELCOME_RETURNS[params[:return_to]]
    return if track.nil? || parent_node_id.blank?

    project = current_user.maker_projects.find_by(folder_node_id: parent_node_id.to_s)
    welcome_done_path(track:, project: project.slug) if project
  end

  # WHERE A DELETE LANDS (UX audit B6, 2026-11-02): THE PAGE IT WAS PRESSED ON, read off the referer
  # the way the top bar's Back reads it for its href — ApplicationHelper#back_target_path compares the
  # referer's origin with this request's and DISCARDS it, so only a root-relative path on this
  # origin ever reaches the redirect (CLAUDE.md §14d; never a URL param, which is seven call sites
  # that must agree). The list row, the grid card, the inspector, the right-click menu and a project
  # page's tile all delete from a page that is still there afterwards, so the folder, the type
  # filter and the search the maker was in come back with them.
  #
  # THREE REFERERS NAME THE THING JUST DELETED, and each lands on the folder it was in instead: the
  # file's own page (or anything under it — a history panel's URL), a listing OF the deleted folder,
  # and a listing that has it SELECTED, which loses only `selected` (the rest of the query is the
  # maker's). `scanning` goes too: it is a one-shot marker for the page a rescan lands on, and
  # carrying it would start the poll again. With no usable referer (a direct request, a stripped
  # header) it is the deleted node's own folder, which is what "where it was" means.
  def delete_landing(node)
    folder = files_path(folder: node.parent_node_id)
    back = helpers.back_target_path(default: folder)
    path, query = back.split("?", 2)
    own = file_path(node.node_id)
    return folder if path == own || path.start_with?("#{own}/")
    return back unless path == files_path

    kept = Rack::Utils.parse_nested_query(query.to_s)
    return folder if kept["folder"] == node.node_id

    kept.delete("selected") if kept["selected"] == node.node_id
    kept.delete("scanning")
    kept.empty? ? files_path : "#{files_path}?#{kept.to_query}"
  end
end
