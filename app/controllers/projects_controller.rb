# Server-rendered web UI for the Projects hub: list, create, edit, archive, and the project page
# that ties together its folder, build log, tasks, BOM and releases.
#
# Project data does not live in the file library, so an unreachable backend degrades thumbnails but
# never the page. This controller only reads file metadata; it never writes, moves or deletes bytes.
class ProjectsController < ApplicationController
  include Projects::MemberScoped
  include Projects::PublishingTab

  before_action :set_project, only: %i[show edit update destroy]

  # ?move_conflict=<id>: the prompt an attach leaves when its auto-move into this project's folder
  # hit a name collision. Shared with the file page, since an attach can come from either.
  include MoveConflicts

  # "Edit in <Addon>" on attachment tiles, the same right-click menu as the Files page.
  include AddonOrigins

  # No "status" sort (2026-12-11): a project is archived or it is not, and the archived ones have
  # their own view. A stale `?sort=status` reads as the default, through `presence_in`.
  SORTS = { "recent" => { updated_at: :desc }, "name" => { name: :asc } }.freeze

  QUERY_MAX = 80

  DEMO_PUBLISH_REFUSAL = "The shared demo can't publish projects: everything made here stays " \
                         "private and is reset every night.".freeze

  # Live projects, newest activity first; `?archived=1` swaps in the archived ones. Archived or not
  # is the only state the web shows: the column's other values are the v1 API's, not this page's.
  def index
    # `== "1"`, not `.present?`: a checkbox submits "0" for off.
    @archived_view = params[:archived] == "1"
    # Applied before the archived partition, so a tag narrows both views.
    @tag = params[:tag].presence
    # The Files search idiom, so SearchController's "See all" link narrows the same way. `ESCAPE '\'`
    # is required: SQLite has no default LIKE escape, so sanitize_sql_like alone is inert there.
    @q = params[:q].to_s.strip.first(QUERY_MAX).presence
    # `presence_in` makes an unknown value read as no filter rather than an empty page.
    @kind = params[:kind].presence_in(Project::KINDS)
    scope = current_user.projects.includes(:file_attachments)
    scope = scope.tagged_with(@tag) if @tag
    scope = scope.where(kind: @kind) if @kind
    if @q
      # `projects.name`, not bare `name`: tagged_with joins tags, which has a `name` too.
      scope = scope.where("LOWER(projects.name) LIKE ? ESCAPE '\\'",
                          "%#{Project.sanitize_sql_like(@q.downcase)}%")
    end
    @sort = params[:sort].presence_in(SORTS.keys) || "recent"
    all = scope.order(SORTS.fetch(@sort)).to_a
    archived, live = all.partition(&:archived?)
    @projects = @archived_view ? archived : live
    @archived_count = archived.size
    @covers = Previews::ThumbnailMap.for(current_user, @projects.filter_map(&:cover_node_id))
    # Tags in use across the user's projects, for the filter chips: one query.
    @project_tags = current_user.tags.joins(:taggings)
                                .where(taggings: { taggable_type: "Project" })
                                .distinct.order(:name).pluck(:name)
    # The kinds this user has, for the chips. `other` is the column default, so a chip for it filters
    # nothing useful. Asked of all projects rather than `scope`, or filtering by one kind would leave
    # no way back.
    @project_kinds = current_user.projects.distinct.order(:kind).pluck(:kind) - [ "other" ]
  end

  def show
    # First open, for the "New" badge. `update_column` on purpose: no `updated_at` bump, because the
    # lists order by `updated_at` and merely opening a project must not reorder them.
    @project.update_column(:opened_at, Time.current) if @project.opened_at.nil?

    # Ensure the project's folder, best-effort: a port failure leaves the page rendering with no
    # folder rather than a 500. It runs before the hub is built, which reads the folder_node_id this
    # writes; looking at a folder must never be what mints it (docs/invariants/project-intake.md).
    # A folder in the trash answers nil on purpose; the rescue is for port failures only.
    begin
      @project.ensure_library_folder!
    rescue StandardError
      nil
    end

    # Edit mode turns on chrome only. `path_parameters`, not `params`: it arrives only as a route
    # default, so `?editing=1` on the plain URL cannot switch it on.
    @editing = request.path_parameters[:editing] == "1"
    # Everything the page shows is the hub's to load (Project::Hub); this action hands it what the
    # request asked for and decides what to render.
    @hub = @project.hub(editing: @editing, at: open_folders, add: params[:add], draft: draft_view)
    # A draft naming a panel that does not offer that view is a 404, raised here and not mid-render.
    draft_panel = @hub.draft_panel
    # Upload targets the project's folder; with none available the top bar asks with the chooser
    # rather than guess the root. Quiet (not primary) in the editor, whose one primary is Save
    # (design-system.md rule 13).
    listing = @hub.listing
    use_folder_destination(listing.folder_id, path: listing.path, primary: !@editing) if listing.available?
    # Set here because projects/_view_toggle reads it.
    @switched_panel = switched_panel
    @addon_origins = addon_origins_for(@hub.menu_node_ids)
    @move_conflict = move_conflict_prompt
    # A one-shot render hint from Projects::ScansController, in the URL rather than the session so
    # the reload drops it.
    @scan_started = params[:scanning] == "1"

    if draft_panel
      render partial: "projects/panel_body", locals: { key: draft_panel, extra: {} }, layout: false
    elsif @switched_panel
      render turbo_stream: switched_panel_streams
    elsif (@frame_key = frame_panel_key)
      # A template, not a partial, so it renders in layouts/turbo_rails/frame, whose real <head>
      # lets Turbo record the promoted visit; otherwise Back shows the wrong folder.
      render :panel_frame
    end
  end

  def new
    @project = current_user.projects.new(status: "planning")
  end

  def create
    @project = current_user.projects.new(project_params)
    result = @project.save_with_folder if demo_may_publish?(@project)
    if result&.created?
      redirect_to project_path(@project), notice: result.notice, alert: result.alert
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit; end

  # Assign, then ask, then save, so the demo's refusal sees the state the save would leave.
  def update
    @project.assign_attributes(project_params)
    # The Publishing tab posts here too, and both outcomes return to it. `return_to` is a literal
    # flag resolved to this project's own tab, never a URL, so there is no open redirect (§14d).
    # A refusal re-renders the tab with what was typed, 422 so Turbo renders it in place.
    from_publishing = params[:return_to] == "publishing"
    if demo_may_publish?(@project) && @project.save
      redirect_to (from_publishing ? publishing_project_path(@project) : project_path(@project)), notice: publish_notice
    elsif from_publishing
      load_publishing
      render "projects/publishings/show", status: :unprocessable_entity
    else
      render :edit, status: :unprocessable_entity
    end
  end

  # Soft archive: keeps the record and its history.
  #
  # "Not a project" and "Archive" are one write with two sentences. Archiving is the dismissal: an
  # archived project keeps folder_node_id, so discovery never offers its folder again
  # (docs/invariants/project-intake.md). `dismiss` changes the flash and nothing else, so the
  # write cannot drift between two doors.
  def destroy
    dismissing = params[:dismiss] == "1"
    @project.archive!
    notice = if dismissing
      "“#{@project.name}” is not a project. Its folder stays in your library, and the app " \
      "won't adopt it again."
    else
      "Archived #{@project.name}."
    end
    redirect_to projects_path, notice:
  end

  private

  # The shared demo publishes nothing (Tinkerex::Demo). Refused on create and update through the
  # validation-error branch, so each form shows it like any other refusal. It asks about the state
  # the save would leave, so saving a demo project private always works.
  def demo_may_publish?(project)
    return true unless project.published? && Tinkerex::Demo.demo?(current_user)

    project.errors.add(:base, DEMO_PUBLISH_REFUSAL)
    false
  end

  # `?at[<panel id>]=<node id>`: each panel's open folder, as a plain Hash for the hub. Anything
  # that is not a set of pairs opens none.
  def open_folders
    raw = params[:at]
    raw.to_unsafe_h if raw.is_a?(ActionController::Parameters)
  end

  # One panel in a view the editor's draft chose and has not saved, as [panel key, view]. Only the
  # editor has drafts: on the page itself `panel` names the panel a view button switched.
  def draft_view
    [ params[:panel].to_s, params[:view].to_s ] if @editing && params[:panel].present?
  end

  # The folder panel a Turbo Frame request names (a folder tile or path-bar link), or nil for the
  # whole page. The header is matched against each panel's frame id, so the key that reaches
  # `render` is the layout's own element. The editor never gets one.
  def frame_panel_key
    id = turbo_frame_request_id
    return if @editing || id.blank?

    @hub.panel_layout.visible.find { |k| @hub.panel_layout.folder?(k) && helpers.panel_frame_id(k) == id }
  end

  # The panel a view button just switched, or nil for the whole page. Projects::PanelsController
  # redirects here with `panel=<key>`, and Turbo follows with the form's Accept header. All three
  # must hold, and failing any is the page, never an error:
  #   * the request takes a stream (no JavaScript gets the page);
  #   * the key is visible and offers views (Turbo sends that Accept on every form's redirect here,
  #     and a stream naming a section the page lacks would silently change nothing);
  #   * not the editor, whose own `panel` means a draft's view.
  # `find` over the visible keys returns the layout's own string, never the parameter's.
  def switched_panel
    return if @editing || !request.accepts.include?(Mime[:turbo_stream])

    key = @hub.panel_layout.visible.find { |k| k == params[:panel] }
    key if key && Project::Kind.offered_views(key).any?
  end

  # The switched panel, replaced by id: the Files panel by its layout key, a folder panel by its
  # Turbo Frame id (replacing the inner section would nest a frame in the frame). Nothing else in the
  # document changes. With `files=1` the Files panel comes too, since its recent row depends on which
  # folders are in the browser view; it goes second, because Turbo focuses the first marked element
  # and that must be the pressed button.
  def switched_panel_streams
    keys = [ @switched_panel ]
    keys << "attachments" if params[:files] == "1" && @hub.panel_layout.folder?(@switched_panel)
    keys.map do |key|
      target = @hub.panel_layout.folder?(key) ? helpers.panel_frame_id(key) : key
      turbo_stream.replace(target, partial: "projects/panel_body", locals: { key: key, extra: {} })
    end
  end

  # `cover_clear` is not a column, so it is read here rather than permitted (permitting it would
  # raise on update). Clearing wins over choosing, by the order of the two lines.
  #
  # `cover_node_id` is not validated against a live node on purpose: every surface that renders a
  # cover looks it up through current_user, so a foreign id resolves to nothing, not a leak.
  #
  # `status` IS NOT PERMITTED (2026-12-11): the web shows a project as archived or not, and Archive
  # and Unarchive are #destroy's and Projects::ArchivesController's buttons. The column's other
  # values belong to the v1 API, which the desktop client still writes.
  #
  # `description` IS NOT PERMITTED EITHER (2026-12-11): the README is the description. The column
  # stays, written by the v1 API, and Readme.template_for starts a new README from it.
  def project_params
    attrs = params.require(:project).permit(:name, :cover_node_id, :tag_list,
                                            :visibility, :license, :autofile, :kind, :stack_versions)
    attrs[:cover_node_id] = nil if params[:project][:cover_clear] == "1"
    # "Use my default" is blank and must store NULL, never false: NULL follows the owner's setting
    # (Project#stacking?).
    attrs[:stack_versions] = attrs[:stack_versions].presence if attrs.key?(:stack_versions)
    attrs
  end

  # What a visibility change did, in the maker's terms: publishing makes every file in the folder
  # and every attached file downloadable, and a maker cannot consent to what nobody told them.
  # `saved_change_to_visibility?`, not `published?`, so renaming does not re-announce a publication.
  def publish_notice
    return "Saved #{@project.name}." unless @project.saved_change_to_visibility?
    return "#{@project.name} is private again. Its public page is gone." unless @project.published?

    url = public_project_url(@project.user.handle, @project.slug,
                             **(@project.unlisted? ? { k: @project.unlisted_token } : {}))
    who = @project.unlisted? ? "anyone with that link" : "anyone"
    "Published at #{url}. Everything in the project's folder, and every file attached to it, is now downloadable by #{who}."
  end
end
