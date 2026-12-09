# Server-rendered web UI for the file library: list, view, upload, edit, delete. The bytes, the
# embed and inspector, the polls, the scan, the two-phase upload, rename, move and history are
# their own controllers under app/controllers/files/.
#
# Bytes never flow through Rails (CLAUDE.md §15): a chunk_remote upload goes browser -> storage
# through FileLayer#begin_upload/#finalize_upload (Files::UploadsController), the same two-phase
# machinery the desktop client uses, and a download is whatever Delivery the port answers with.
#
# The share backend is the deliberate exception (§14a): a mounted directory has nothing to presign,
# so Rails serves it with `send_file`, which streams from the path. Do not "fix" this back to a
# presign: there is no URL to sign.
class FilesController < ApplicationController
  # `#viewer_for`: which viewer, and the board if the file is one. The sessionless public file page
  # asks it too; see app/controllers/concerns/file_preview.rb.
  include FilePreview
  # `#viewer_state_for`: everything files/_viewer is handed on a maker's page. Maker-only, so it is a
  # separate concern from FilePreview, which a visitor's page includes too.
  include FileViewer

  # ?move_conflict=<id>: the prompt an attach leaves when its auto-move into the project folder hit
  # a name collision. Shared with the project page, since an attach can come from either.
  include MoveConflicts

  # The batch loop (#write_batch) and the project-folder intake nudge, with the sentences that
  # report both. Shared with Files::UploadsController and Projects::UploadsController.
  include UploadBatch
  include ProjectFolderIntake

  # "Edit in <Addon>" for a file an addon produced, shared with ProjectsController#show.
  include AddonOrigins

  # Two upload flows, one per deployment:
  #   port_writable: false (chunk_remote) -> the two-phase presigned flow, Files::UploadsController.
  #   port_writable: true (share, s3) -> #create: the bytes come up in one multipart POST.
  # Gated before the call, never rescued (§14a). The two-phase flow gates on `syncable`, not on
  # `!port_writable`: a backend with neither flow must be refused, not sent to a door it cannot use.
  require_capability! :port_writable, only: :create,
                                      hint: "Upload through POST /files/begin_upload then " \
                                            "POST /files/finalize_upload -- the two-phase " \
                                            "presigned flow. Chunk mode accepts uploads; it " \
                                            "just does not take the bytes through Rails (§15)."

  # The shared demo's per-file cap, on both upload doors, after the capability gate and before the
  # door touches the port. See DemoUploadCap.
  include DemoUploadCap
  before_action :refuse_oversized_demo_upload!, only: :create

  # Re-exposed because other files cite `FilesController::X`. Same objects, never literals: a
  # literal is a second definition, and architecture_invariants_test.rb asserts identity. The
  # owners are FileDelivery (shared with the public route) and FilePreview (whose `#preview_kind`
  # looks its constants up lexically).
  SAFE_INLINE_TYPES = FileDelivery::SAFE_INLINE_TYPES

  MEASURABLE_EXTS = FilePreview::MEASURABLE_EXTS
  KICANVAS_EXTS   = FilePreview::KICANVAS_EXTS
  GERBER_EXTS     = FilePreview::GERBER_EXTS

  # The port's error classes mapped once for this controller and every Files::* door (§14a).
  # `FilesController::UNREACHABLE` resolves through this include.
  include FileLayerRescues
  # The editability rule, the HTML sandbox frame and the save doors' error shape.
  include FileEditing
  # The attach control and the library path (#show).
  include FileDetails
  # The type filter's whitelist (#index). EXT_RE and MAX_EXTS live there.
  include FileTypeFilter

  # GET /files: one folder's children, scoped by `parent_node_id` (a node_id string, not the integer
  # `id`), so it works on every backend. `params[:folder]` absent or invalid is the library root.
  #
  # A type filter (`?ext=`) or a search (`?q=`) is a question about the whole library, so that mode
  # is flat, ignores ?folder= rather than intersecting with it, and is capped at FLAT_LIMIT.
  #
  # Size and mtime come from the port's `stat_all`, never a loop over `stat` (one query per row).
  # A node tombstoned between the two reads has no key in the answer and is dropped by `select!`,
  # so one vanished row never 404s the page and `info` is never nil in the view.
  def index
    @view = resolve_view
    @sort, @dir = resolve_sort
    # Read before the two scopes, which both use it, so flat and folder mode cannot answer the
    # question differently (§14a).
    @show_hidden = resolve_hidden
    # Version stacks follow the account setting; the page has no switch of its own. Read before
    # either scope, because a paged stacked folder pages its figures, which changes the query.
    @stacking = current_user.stack_versions
    @stacks = Node::VersionStacks::EMPTY
    @exts = resolve_exts
    @q = resolve_query
    # With no types active the base scope includes folders: finding a folder by name is useful too.
    @flat = @exts.any? || @q.present?
    if @flat
      @folder = nil
      @crumbs = []
      # Set so the view never reads an undefined ivar: no folder, so nothing to adopt and no model strip.
      @folder_project = nil
      @folder_model = nil
      # Filters go on the scope, not on the `.order` below, so @match_count counts the rows shown.
      scope = (@exts.any? ? flat_ext_scope(@exts) : current_user.nodes.present).visible_entries(@show_hidden)
      # LOWER on both sides: LIKE is case-insensitive on SQLite and not on Postgres (§14e).
      # `ESCAPE '\'` is load-bearing: SQLite has no default escape character, so without it the
      # backslashes sanitize_sql_like inserts match literally and a search for "%" finds nothing.
      scope = scope.where("LOWER(name) LIKE ? ESCAPE '\\'",
                          "%#{Node.sanitize_sql_like(@q.downcase)}%") if @q
      @match_count = scope.count
      # Ordered by the user's sort in SQL, because under a LIMIT the order selects the rows (see
      # flat_order). The "type" ranking needs active extensions, so a search without types sorts by name.
      sort_key = (@exts.empty? && @sort == "type") ? "name" : @sort
      @nodes = scope.order(flat_order(@exts, sort_key, @dir)).limit(FLAT_LIMIT).to_a
      @truncated = @match_count > FLAT_LIMIT
      # A stack never crosses a folder, so a flat view's stacks are built from the rows this page
      # holds. Past FLAT_LIMIT a stack may be missing members, which the truncation banner owns up to.
      @stacks = Node::VersionStacks.for_nodes(current_user, @nodes.select(&:file?).map(&:node_id)) if @stacking
    else
      @folder = current_folder
      @crumbs = folder_crumbs(@folder)
      # The project that claims this folder, if any, so the menu offers "Open project" instead of a
      # verb that would be refused. Unscoped on status: an archived project still owns its folder.
      # One query, constant in N (page_query_budget_test.rb).
      @folder_project = @folder && current_user.projects.find_by(folder_node_id: @folder.node_id)
      # The folder's 3D model, for the model strip. A project's claim wins.
      @folder_model = (@folder && @folder_project.nil?) ? Model.shown_in_folder(current_user, @folder.node_id) : nil
      load_model_strip(@folder_model) if @folder_model
      # The display filter goes on the scope, not on the `.order` chain, so @child_count and the
      # pages count what is shown.
      scope = current_user.nodes.present.where(parent_node_id: @folder&.node_id)
                          .visible_entries(@show_hidden)
      @paged = paged_folder?
      # The whole folder's stacks, never one page's, or a stack straddling a page edge would be two.
      @stacks = Node::VersionStacks.in_folder(current_user, @folder&.node_id, show_hidden: @show_hidden) if @stacking
      # A paged folder pages figures: every stack member but its first (by the name order) leaves
      # the query, so the count and OFFSET count what the page draws and no page shifts.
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
    # The top bar's Upload and New target the validated folder: a stale ?folder= renders the root
    # and must upload to the root it shows.
    use_folder_destination(@folder&.node_id, path: Array(@crumbs).map(&:name).join("/"), primary: true)
    @stack_extra = stack_members_beyond_page
    @info_by_node = FileLayer.current.stat_all(current_user, node_ids: (@nodes + @stack_extra).map(&:node_id))
    @nodes.select! { |node| @info_by_node.key?(node.node_id) }
    @stack_extra.select! { |node| @info_by_node.key?(node.node_id) }
    # After select!, so a vanished node is never asked for an mtime it does not have. Flat mode and
    # paged folders are already ordered by SQL; one order, expressed once, so they are not re-sorted.
    @nodes = sort_nodes(@nodes, @info_by_node, @sort, @dir) unless @flat || @paged
    # What the page draws, in order: a node id, or a Stack where its first member stood. After the
    # sort. A stack missing a member (vanished between reads) is drawn as its surviving files.
    @node_by_id = (@nodes + @stack_extra).index_by(&:node_id)
    @figures = @stacks.collapse(@nodes.map(&:node_id)).flat_map do |figure|
      next [ figure ] unless figure.is_a?(Node::VersionStacks::Stack)

      live = figure.node_ids.select { |id| @node_by_id.key?(id) }
      live.size == figure.size ? [ figure ] : live
    end
    @figure_count, @item_count =
      if @flat then [ @match_count - @stacks.folded, @match_count ]
      elsif @paged then [ @child_count, @child_count + @stacks.folded ]
      else [ @figures.size, @nodes.size ]
      end
    # The selection: a file in this listing, or nothing. A stale, foreign or off-page id is ignored,
    # since a shared link outlives its file. Checked against rows in hand, so it never names a node
    # the page does not render.
    requested = params[:selected].presence
    @selected = requested if requested && @node_by_id[requested]&.file?
    @folder_paths = @flat ? folder_paths_for(@nodes) : {}
    # Note counts, addon origins and thumbnails are each one call per page, never per row.
    shown_ids = @node_by_id.keys
    @note_counts = current_user.notes.where(node_id: shown_ids).group(:node_id).count
    @addon_origins = addon_origins_for(shown_ids)
    # `@info_by_node` is passed in rather than re-stat'd: on share a second stat_all is a filesystem
    # stat per node.
    @thumb_by_node = Previews::ThumbnailMap.from_info(current_user, shown_ids,
                                                            @info_by_node, backfill: true)
    # Library-wide in both modes on purpose: it is the control for choosing a whole-library view.
    @ext_facets = ext_facets
  end

  # GET /files/:node_id: view a single file. Size and content come from the port's FileInfo, which
  # every backend answers; `current_version` is nil on share and s3.
  def show
    @node = current_user.nodes.present.find_by!(node_id: params[:id])
    # The same answer the model page's pane asks for. `@kind` is final here, before `@editable` reads it.
    @viewer = viewer_state_for(@node)
    @info = @viewer.info
    @kind = @viewer.kind
    @thumbnail = @viewer.thumbnail
    # Decides the commit box and pending count. Editing does not depend on it: outside a working
    # tree the editor shows the no-history note instead (docs/invariants/git-editing.md).
    @repo_root = Library::WorkingTree.new(current_user).root_for(@node)
    @editable  = editable_here?(@node, @kind, @repo_root)
    # The link into the commit box. Without it the box is reachable only by typing its URL. On a
    # backend without local_worktree the edit is still saved, just committed elsewhere.
    @committable_here = @repo_root.present? && FileLayer.current.capabilities.local_worktree?
    @pending_count = @repo_root && RepoEdit.pending_for(current_user, @repo_root.node_id).count
    @attached_projects, @projects = attach_choices_for(@node)
    @notes = current_user.notes.where(node_id: @node.node_id).order(created_at: :desc).to_a
    @new_note = current_user.notes.new(node_id: @node.node_id)
    # Both directions of the connected panel in one query; both halves are indexed.
    links = current_user.file_links.touching(@node.node_id).order(:created_at).to_a
    # Liveness is answered here, never by the link row (§14a): a link whose partner is a tombstone
    # is dropped now, and FileAttachment::Reaper destroys the row only once the undo window closes.
    partners = current_user.nodes.present
                           .where(node_id: links.flat_map { |l| [ l.from_node_id, l.to_node_id ] }.uniq)
                           .index_by(&:node_id)
    # Resolved here rather than in the template, so the direction rule (FileLink's KINDS) has one home.
    @derived_from = pick_links(links, partners, "derived_from", :from) # this file's sources
    @derived      = pick_links(links, partners, "derived_from", :to)   # what came out of this file
    @photos       = pick_links(links, partners, "photo_of",     :to)   # pictures OF this file
    @depicts      = pick_links(links, partners, "photo_of",     :from) # what this picture shows
    @link_thumbs = Previews::ThumbnailMap.for(current_user, @photos.map { |_l, n| n.node_id })
    @addon_origins = addon_origins_for([ @node.node_id ])
    @move_conflict = move_conflict_prompt
    # One Library::Tree for the path row and the rendered Markdown's links.
    tree = current_user.library_tree
    @library_path = library_path_for(@node, tree)
    # One port read of this file's bytes. §2/§14a forbid pulling the catalog in a read path, not
    # reading the file a page is about. MarkdownFile caps the size and degrades to the source view.
    if @kind == :text && @info&.content_token && FileAttachment.markdown?(@node.name)
      @markdown = MarkdownFile.for(user: current_user, node: @node, size: @info.size, tree:)
    end
    @html_frame_url = html_frame_url_for(@node, @info)
    # The breadcrumb's folder chain: one lookup per ancestor, so it grows with depth, not folder size.
    parent = @node.parent_node_id &&
             current_user.nodes.present.find_by(node_id: @node.parent_node_id, kind: "dir")
    @crumbs = folder_crumbs(parent)
    use_folder_destination(parent&.node_id, path: @crumbs.map(&:name).join("/"))
  end

  # PATCH /files/:id: the editor's Save. Any text file, in a repository or not; outside one the
  # editor names the trade (no history) instead of refusing. `root` is nil outside a repository, and
  # Node::TextSave records a pending git edit only when it is present.
  #
  # The token check is not optional: `base_token` is the content the editor loaded, and if the file
  # changed since, a last-write-wins save would silently destroy that edit. 409, nothing written.
  def update
    node = current_user.nodes.present.find_by!(node_id: params[:id])
    root = Library::WorkingTree.new(current_user).root_for(node)
    return render_save_error(:unprocessable_entity, "This file is too large to edit here.") unless editable?(node)
    unless editable_without_history?(node, root)
      # The server enforces this, not the hidden editor: a hand-rolled PATCH must be refused too.
      return render_save_error(:unprocessable_entity,
                               "This library keeps no history for this file, so it can only be " \
                               "edited here as Markdown or plain text.")
    end

    # The stale check, the node-reusing `replace: true` write, the pending git edit and the preview
    # re-enqueue all live in Node::TextSave, shared with the project README door.
    result = current_user.save_library_file(node:, parent_node_id: node.parent_node_id,
                                            name: node.name, body: params[:content], base_token: params[:base_token],
                                            repo_root_node_id: root&.node_id)
    return render_save_error(result.status, result.error) unless result.ok

    render json: { ok: true, content_token: result.content_token }
  rescue FileLayer::FetchError
    render_save_error(:service_unavailable, UNREACHABLE)
  end

  # POST /files: the share/s3 upload, bytes up in one multipart POST straight to the port. A mounted
  # directory has nothing to presign (§14a). The capability is `port_writable`, not "is share",
  # because s3 could presign a PUT one day. chunk_remote never reaches here: the gate above refuses it.
  def create
    uploads = Array(params.require(:file))
    # Batches are HTML-only. The JSON callers (importer and measure controllers, via
    # uploadPortFile) post one file and read back its one node_id.
    if uploads.size > 1 && !request.format.html?
      return render(json: { error: "one file per JSON upload" }, status: :unprocessable_entity)
    end

    written, refused, errors = write_batch(uploads, parent_node_id: params[:parent_node_id])

    if written.empty?
      # One refused file re-raises so the class-level rescue_from renders it: a redirect for HTML,
      # `{ error: }` at 422 for JSON. A redirect sent to the JSON door reads as a 406 there.
      raise errors.first if uploads.size == 1 && errors.any?

      return redirect_back_or_to(files_path, alert: refused_sentence(refused))
    end

    info = written.last
    # One sweep for the whole batch, after every write: intake sweeps the project root, so one call
    # files everything that landed.
    intake_result = intake_project_folder(info.node_id)

    # An upload from the onboarding wizard's Files step lands on its Done step. After the sweep, so
    # Done lists the files already filed. HTML only.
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
    # JSON answers directly with the new node_id: a fetch() that follows a redirect cannot read it
    # back, and #show has no JSON responder (a followed redirect would 406). The notice is the same
    # sentence the HTML branch shows, because a save beside a source file can land in a project root.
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

  # DELETE /files/:id: one call to the port on every backend. On share/s3 the port moves the bytes
  # to `.trash` before tombstoning; a bare tombstone would be revived by the next scan, which still
  # sees the file. A directory cascades on every backend: the tombstone reaches the whole subtree or
  # nothing. Never substitute a per-node tombstone, which orphans every descendant and wedges the
  # scan's mass-deletion guard (§14a).
  #
  # It lands on the page the maker deleted from (#delete_landing), never the library root.
  def destroy
    node = current_user.nodes.find_by!(node_id: params[:id])
    FileLayer.current.delete(current_user, node_id: node.node_id)
    flash[:notice_link] = { "label" => "Open Trash", "href" => trash_index_path }
    redirect_to delete_landing(node), notice: "Deleted #{node.name}. It is in Trash."
  rescue FileLayer::UnsupportedOperation
    # Every adapter refuses before its first move, so nothing was deleted and the maker goes back
    # to the page they pressed Delete on.
    hint = node.dir? ? " A folder holding a great many files may need some of them deleted first." : ""
    redirect_to helpers.back_target_path(default: files_path(folder: node.parent_node_id)),
                alert: "#{node.name} couldn't be moved to Trash, and nothing was deleted.#{hint}"
  end

  private

  # The live partners of `links` of one kind, where `@node` is the `end_` (:from or :to) of each
  # pair. No query: `partners` is #show's one lookup.
  def pick_links(links, partners, kind, end_)
    mine, theirs = end_ == :from ? %i[from_node_id to_node_id] : %i[to_node_id from_node_id]
    links.filter_map { |l|
      partners[l.public_send(theirs)] && [ l, partners[l.public_send(theirs)] ] if
        l.kind == kind && l.public_send(mine) == @node.node_id
    }
  end

  # List or grid. An explicit `?view=` wins and is remembered in a cookie, so it survives folder
  # navigation. Only known values are honoured; junk falls back to the default.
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

  # Whether dot-prefixed entries are shown. A cookie, like `view` and `sort`, because the choice must
  # survive clicking into a folder through plain folder links. Compare with "1", never `present?`:
  # the Hide link sends `?hidden=0`, which is present. The whitelist keeps junk out of the cookie.
  HIDDEN_VALUES = %w[0 1].freeze

  def resolve_hidden
    requested = params[:hidden].presence
    if HIDDEN_VALUES.include?(requested)
      cookies[:files_hidden] = { value: requested, expires: 1.year }
      return requested == "1"
    end
    cookies[:files_hidden] == "1"
  end

  # The stack member that stays in a paged folder's query: the one folder_page_order puts first, by
  # the same two keys, so the stack takes its first member's place.
  def stack_anchor(stack, dir)
    names = stack.members.sort_by { |m| [ m.name.downcase, m.name ] }
    (dir == "desc" ? names.last : names.first).node_id
  end

  # Members of stacks on this page that a paged folder's query left out. One query; none without a stack.
  def stack_members_beyond_page
    on_page = @nodes.to_set(&:node_id)
    missing = @stacks.stacks.select { |s| s.node_ids.any? { |id| on_page.include?(id) } }
                     .flat_map(&:node_ids).reject { |id| on_page.include?(id) }
    missing.empty? ? [] : current_user.nodes.present.where(node_id: missing).to_a
  end

  # Sort key and direction, whitelisted like resolve_view and stored as one "key:dir" cookie.
  # `?dir=` without `?sort=` is ignored.
  SORTS = %w[name type modified].freeze
  DEFAULT_SORT = "name".freeze
  DIRS = %w[asc desc].freeze

  # Rows per folder page. The cost of a big folder is per-row rendering, so the fix is fewer rows.
  # Paged, not capped: a capped folder would hide children with no way to reach them.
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

  # The unpaged folder view sorts in Ruby: "type" is the extension, and there is no portable SQL
  # expression for it across SQLite and Postgres.
  #
  # Ruby's sort is not stable, so the input index breaks ties (the query's name order, so ties stay
  # alphabetical). Direction negates the comparison rather than reversing the result, so ties stay
  # ascending either way, matching flat_order's SQL.
  #
  # Directories go after files; a symlink is not a directory, so it groups with files.
  def sort_nodes(nodes, info, key, dir)
    sign = (dir == "desc") ? -1 : 1
    ordered = nodes.each_with_index.sort { |(a, ai), (b, bi)|
      ((sort_key(a, info, key) <=> sort_key(b, info, key)) * sign).nonzero? || (ai <=> bi)
    }.map(&:first)
    files, dirs = ordered.partition { |node| !node.dir? }
    files + dirs
  end

  # Only the name sort pages, because paging needs SQL to express the display order:
  #   - `type` is computed (see sort_key), and reproducing it in SQL means two dialects kept in step
  #     with FilesHelper#file_type_label forever.
  #   - `modified` reads the port's mtime, not `nodes.mtime`; swapping one for the other in an
  #     ORDER BY would silently change what "Modified" means per backend.
  # So a folder sorted by Type or Modified still loads whole.
  def paged_folder? = @sort == DEFAULT_SORT

  # The name sort in SQL. It must match sort_nodes exactly or paging drops and duplicates rows across
  # page edges: directories last (`kind = 'dir'`, since a symlink counts as a file), then LOWER(name),
  # then `name` as a deterministic tie-break. Arel, not interpolation: `dir` comes from the query string.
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

  # Clamped to a real page, so an out-of-range page never renders blank. `to_s` first: Rack hands
  # `?page[]=2` over as an Array, and `to_i` on it would 500.
  def resolve_page(pages)
    params[:page].to_s.to_i.clamp(1, pages)
  end

  # Every branch must answer the same Ruby type for a key, or the comparison raises: a nil mtime is 0.
  # "type" must match the Type column's label (FilesHelper#file_type_label): the extension, or the
  # literal "symlink" for a symlink, so a symlink sorts as its own type and not inside the block of
  # the extension it ends in.
  def sort_key(node, info, key)
    case key
    when "type"     then node.symlink? ? "symlink" : File.extname(node.name).downcase.delete(".")
    when "modified" then info[node.node_id]&.mtime || 0
    else                 node.name.downcase
    end
  end

  # Query params every in-page link must carry. `view`, `sort` and `dir` are absent because they are
  # cookies (only the controls that set them carry them). `selected` is the validated @selected,
  # never params[:selected], so an ignored id is not echoed into every link.
  helper_method :files_query_base
  def files_query_base
    { folder: @folder&.node_id, ext: @exts.presence&.join(","), q: @q, selected: @selected }.compact
  end

  # A row's "Details": this listing with that file selected, so the panel opens without JavaScript.
  # `page` rides along on a paged folder, because @selected is honoured only for a row on the page.
  helper_method :details_path_for
  def details_path_for(node_id)
    files_path(files_query_base.merge(selected: node_id, page: (@page if @paged && @page > 1)).compact)
  end

  # The flat view's cap. The truncation is announced: a silent cut would read as "that's all your STLs".
  FLAT_LIMIT = 2000

  # The library search: stripped, bounded, and nil when blank so `if @q` means a search is active.
  QUERY_MAX = 80

  def resolve_query
    params[:q].to_s.strip.first(QUERY_MAX).presence
  end

  # Every extension the user's library holds, with its file count: { "stl" => 42, ... }. The type
  # filter offers exactly these, not the whole vocabulary. Tallied in Ruby, since there is no
  # portable SQL for "the extension"; it is one query whatever N is (page_query_budget_test.rb).
  # Filtered by EXT_RE, so it never offers an option #resolve_exts would ignore.
  def ext_facets
    current_user.nodes.present.where(kind: "file").pluck(:name)
                .each_with_object(Hash.new(0)) do |name, tally|
      ext = File.extname(name.to_s).downcase.delete(".")
      tally[ext] += 1 if ext.match?(EXT_RE)
    end
  end

  # Every live file whose name ends in one of `exts`. The match is Node.with_extension's, shared
  # with Files::PlacesController, so the filter and a place cannot disagree.
  def flat_ext_scope(exts) = current_user.nodes.present.with_extension(exts)

  # The WHERE and the ORDER BY must agree about what "ends in .stl" means, so both read Node's one
  # clause and pattern.
  LIKE_EXT = Node::LIKE_EXT

  def like_pattern(ext) = Node.like_ext_pattern(ext)

  # The flat view's ORDER BY. Under a LIMIT the order selects which rows appear, so it must be the
  # user's sort in SQL, never a name order re-sorted in Ruby. "type" ranks with a CASE over the
  # active extensions, which flat mode knows; the folder view does not, so it sorts in Ruby.
  def flat_order(exts, key, dir)
    direction = (dir == "desc") ? "DESC" : "ASC"
    # Ties: bare `name` ascending, matching the folder view's `order(name: :asc)` so the two views
    # agree (change both together), then `node_id` to make the order total (names repeat across folders).
    tail = "name ASC, node_id ASC"
    sql, *args =
      case key
      when "modified"
        # A NULL sorts first on SQLite and last on Postgres; sort_key reads nil as 0 too.
        [ "COALESCE(mtime, 0) #{direction}, #{tail}" ]
      when "type"
        ranked = exts.sort
        whens = ranked.each_with_index.map { |_, i| "WHEN #{LIKE_EXT} THEN #{i}" }
        # The ELSE is unreachable but required: a CASE without one yields NULL, which sorts
        # differently on SQLite and Postgres.
        [ "CASE #{whens.join(' ')} ELSE #{ranked.size} END #{direction}, #{tail}",
          *ranked.map { |e| like_pattern(e) } ]
      else
        # LOWER, because sort_key downcases.
        [ "LOWER(name) #{direction}, #{tail}" ]
      end
    Arel.sql(ActiveRecord::Base.sanitize_sql_array([ sql, *args ]))
  end

  # node_id -> "cad/sub" for the flat view's Folder column. One query for the user's dirs, never a
  # parent walk per row. `path_for` answers nil for an unresolvable chain, which the view renders as
  # "Library" rather than a made-up path.
  def folder_paths_for(nodes)
    tree = current_user.library_tree
    nodes.to_h { |n| [ n.node_id, tree.path_for(n.parent_node_id) ] }
  end

  # The model strip's extras, none growing with the folder. The cover is checked for liveness
  # because it is an unvalidated column, and a dead one would spin forever.
  def load_model_strip(model)
    cover = model.cover_node_id
    @strip_cover_live = cover.present? && current_user.nodes.present.exists?(node_id: cover, kind: "file")
    @strip_covers = Previews::ThumbnailMap.for(current_user, @strip_cover_live ? [ cover ] : [])
    @strip_print_runs = model.print_runs.reorder(printed_on: :desc, id: :desc).to_a
    @strip_printers, @strip_materials = PrintRun.composer_choices(current_user)
    @strip_projects = model.project_choices_for(current_user)
  end

  # `params[:folder]` is user input. Accepted only when it names a live `dir` the current user owns;
  # anything else is the root (nil). The `current_user.nodes` scope is what makes a foreign id
  # unfindable rather than a leak.
  def current_folder
    id = params[:folder].presence
    return nil if id.nil?

    current_user.nodes.present.find_by(node_id: id, kind: "dir")
  end

  # Root-most first, for the breadcrumb. Every hop is scoped to current_user, so a foreign or broken
  # parent ends the walk, and `visited` stops a cycle a corrupt row could create.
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

  # Where the wizard's upload goes back to, or nil. `return_to` is an allowlisted track name, never
  # a URL, and the project is found from the folder the bytes went into.
  WELCOME_RETURNS = { "welcome_files" => "files", "welcome_models" => "models" }.freeze

  def welcome_return_path(parent_node_id)
    track = WELCOME_RETURNS[params[:return_to]]
    return if track.nil? || parent_node_id.blank?

    project = current_user.projects.find_by(folder_node_id: parent_node_id.to_s)
    welcome_done_path(track:, project: project.slug) if project
  end

  # Where a delete lands: the page it was pressed on, from the referer via back_target_path, which
  # discards a foreign origin (CLAUDE.md §14d). Three referers name the deleted thing and land on its
  # folder instead: the file's own page (or below it), a listing of the deleted folder, and a listing
  # with it selected (which drops only `selected`). `scanning` is dropped too, or the poll restarts.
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
