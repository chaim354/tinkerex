# Make the catalog agree with what is in a project's library folder: attach every file under it,
# and file whatever is loose at its root into a category subfolder — plus whatever sits in its
# `other/` that the user's filing rules now send somewhere else (.resortable?).
#
# A sweep rather than a hook on every write: a file can reach a project folder through seven doors
# with no single funnel, and an eighth door would silently skip a hook. This reads `nodes`, which
# all three backends populate, so it covers every door, including future ones.
#
# It adds no new copy of the port_writable? branch: Node::Move owns the move and Library::Folder
# the mkdir. It writes only through those two, and reads bytes only in #board_folder_for (a zip,
# through GerberArchive.for). It touches nothing of Sync::*, the changelog, conflicts, locks or
# the mounts (§14d).
class Project::Intake
  # The run's entry points and caps live in Project::Intake::Run, and the save door's question
  # (.destination_for) in Project::Intake::Prediction. This class is the sweep of one project.
  include Run
  include Prediction

  # What happened to one inbox file: one row for every file #file_all was handed, including those
  # a FetchError abort never reached. `skip` is why the file stayed where it was, nil when filed.
  # `folder` is the destination #place decided on (where it went, where a dry run would send it,
  # or for `:conflict` the occupied folder); nil for a refusal and for every row the abort writes.
  #
  # The folder rides on the row, never in a map beside it, so a door never has to re-derive it
  # from the name (wrong for a board zip, which files in `pcb/` though its name says `archives/`).
  # `folder:` has no default on purpose: every construction site states it.
  Filing = Data.define(:name, :folder, :skip) do
    def initialize(name:, folder:, skip: nil) = super

    def filed? = skip.nil?
  end

  # What one project's intake did: how many files it attached, and one Filing per inbox file.
  #
  # `plan`, `skips`, `moved` and `skipped` are read off `filings`, never stored beside them, so no
  # count can disagree with its list. A real run's plan is moves that happened, a dry run's moves
  # that would.
  #
  # Nothing here may be named `conflicts`: it is one of the ENGINE_ASSOCIATIONS that
  # test/architecture_invariants_test.rb forbids as a bare identifier anywhere in `app/` (§14d).
  Result = Data.define(:attached, :status, :filings) do
    # Every early return in #call files nothing, which is what the default says.
    def initialize(attached:, status:, filings: []) = super

    def plan = filings.select(&:filed?).map { |f| [ f.name, f.folder ] }
    def skips = filings.reject(&:filed?).map { |f| [ f.name, f.skip ] }
    def moved = filings.count(&:filed?)
    def skipped = filings.size - moved

    # The folder `name` collided in, or nil if it did not collide. By name because a name is all
    # a door downstream holds.
    def conflict_folder(name) = filings.find { |f| f.skip == :conflict && f.name == name }&.folder
  end

  # How deep the tree walks go. A backstop against a cycle in `nodes`, which would spin an
  # unbounded walk (fatal on SQLite, which has no statement timeout). It cannot tell a cycle from a
  # genuinely deep tree, so when it runs out with directories unexplored, #warn_if_truncated logs
  # rather than letting a partial sweep read as complete.
  MAX_DEPTH = 32

  # The project whose library folder is an ancestor of `node`, or nil. Asked of the node's own
  # user: the walk climbs that user's tree and only their projects can claim a folder in it.
  #
  # Walks up, one query per level. MAX_DEPTH is what guarantees termination; the visited set only
  # makes a cycle cheaper to give up on and cannot change the answer, since a cycle only re-presents
  # nodes already checked. One pluck up front means each level compares against a hash.
  def self.owning_project(node)
    user = node.user
    by_folder = user.projects.where.not(folder_node_id: nil)
                    .pluck(:folder_node_id, :id).to_h
    return nil if by_folder.empty?

    current = node.parent_node_id
    seen = Set.new
    MAX_DEPTH.times do
      return nil if current.blank?
      id = by_folder[current]
      return user.projects.find_by(id:) if id
      return nil unless seen.add?(current)
      current = user.nodes.where(node_id: current).pick(:parent_node_id)
    end
    nil
  end

  # Built from the project, and it sweeps as the project's owner. The user is kept on the instance
  # rather than read off each node: the walk's rows are partial selects (WALK_COLUMNS) that carry
  # no `user_id`, so `node.user` raises on them.
  def initialize(project, dry_run: false, move: true)
    @project = project
    @user = project.user
    @dry_run = dry_run
    @move = move
  end

  def call
    folder = live_folder
    return Result.new(attached: 0, status: :no_folder) unless folder

    files = subtree_files(folder)
    # Attach first; the order matters. The attach is the durable half and the move best-effort
    # (Project::Attacher's rule): a collision or an unmounted NAS must never cost the reference.
    attached = attach(files)
    # An attach-only pass is not a sweep and must not stamp. `move: false` is .for_node's
    # over-the-eager-cap path, and stamping "moved 0" would overwrite a real count every time an
    # upload landed in a busy project. That is why #record_sweep! sits below this line.
    return Result.new(attached:, status: :ok) unless @move

    # The per-project opt-out. Attach still runs: "don't file my folder" is about the maker's
    # directories, not about whether the app may know what is in them. Read here, the one method
    # every entry point funnels through, so no caller has to remember it.
    #
    # It does stamp: this pass was allowed to file and chose not to, a sweep with an answer of zero.
    unless @project.autofile?
      record_sweep!(0)
      return Result.new(attached:, status: :ok)
    end

    # The inbox is the root, plus what `other/` no longer holds. Any other subfolder is the user's
    # filing, recorded by position, so there is no state to keep; re-filing it would fight the user
    # every sweep (and on chunk broadcast each round to every device). `other/` is the exception
    # because it is the sweep's own "no rule" answer; only a file whose extension now has a rule
    # leaves it (#resort?).
    inbox = full_records(files.select { |n| n.parent_node_id == folder.node_id || resort?(n) })
    # One nudge for the whole run, not one per file: a device pulls everything after its cursor, so
    # the final head_seq subsumes every earlier one. Batches join, so .for_user's loop over
    # projects also collapses to a single nudge.
    filings = Library::Broadcast.batch(@user) { file_all(inbox) }
    result = Result.new(attached:, status: :ok, filings:)
    record_sweep!(result.moved)
    result
  end

  private

  # Reads, never calls Project#ensure_library_folder!: a sweep must not create `Projects/<slug>`
  # for every project that has none as a side effect of looking. Memoized because #place reads it
  # once per file.
  def live_folder
    return nil if @project.folder_node_id.blank?
    @live_folder ||= @user.nodes.present.find_by(node_id: @project.folder_node_id, kind: "dir")
  end

  # The user's filing rules, read once per instance (one project's sweep), never once per file:
  # FilingRule::Lookup.for costs a query pair per call.
  def filing_rules
    @filing_rules ||= FilingRule::Lookup.for(@user)
  end

  # Project::Folders.folder_for(user, name) over the memoized #filing_rules, which is the whole
  # reason it exists here. Project::Folders.ext_of stays the one definition of the extension.
  def folder_for(name)
    filing_rules.fetch(Project::Folders.ext_of(name), Project::Folders::OTHER)
  end

  # The project's own `other/` directly under its folder, or nil. Looked up, never created, and
  # memoized like #live_folder: #resort? asks once per file of the walk.
  def other_folder_id
    return @other_folder_id if defined?(@other_folder_id)

    @other_folder_id = @user.nodes.present
                            .where(parent_node_id: live_folder.node_id, kind: "dir",
                                   name: Project::Folders::OTHER).pick(:node_id)
  end

  # A file directly in `other/` (never deeper: a folder inside `other/` is the user's) that the
  # rules now file elsewhere. The same predicate .inbox_count counts with.
  def resort?(node)
    node.parent_node_id == other_folder_id && other_folder_id.present? &&
      self.class.resortable?(filing_rules, node.name)
  end

  # A board in a wrapper files with the board. `GerberArchive.for` is the same reader the zip's
  # file page and thumbnail use, so the sweep and the page cannot disagree about what a board is.
  #
  # The one place where filing reads bytes, bounded three ways: only a `.zip` name is opened,
  # `.for` refuses a nil size or anything over `GerberArchive::READ_LIMIT` before reading, and the
  # answer (nil included) is cached by node and content token.
  #
  # An unreachable library answers "not a board", which is harmless: the move that follows raises
  # FetchError and #file_all aborts, so the zip is not filed anywhere. A dry run still reads; a
  # bounded, cached read is not a write, and otherwise the dry run would predict the wrong folder.
  #
  # The folder is the user's own rule for a Gerber layer, since the zip is a layer set. A maker who
  # removed that rule gets `pcb` rather than "other": a board is not an extension nobody has an
  # opinion about.
  BOARD_LAYER_EXT = "gbr".freeze

  def board_folder_for(node)
    return nil unless GerberArchive.archive?(node.name)
    return nil unless GerberArchive.for(user: @user, node:)

    filing_rules.fetch(BOARD_LAYER_EXT, Project::Folders::ROLE_FOLDERS.fetch("pcb"))
  end

  # Every live file in the folder's subtree, breadth-first, one query per level.
  #
  # A dir is descended into and a file collected; a symlink is neither. The visited set, checked
  # before the kind, stops a cycle re-enqueueing a directory and a file being collected twice.
  #
  # Partial select, because this walk scales with the library rather than the work and runs every
  # sweep. WALK_COLUMNS is exactly what the walk, #attach and the inbox test read; `id` rides along
  # because a record without its primary key is a trap for anything that reloads it. Node::Move
  # needs columns this omits, which is why #call reloads the inbox in full before moving anything.
  WALK_COLUMNS = %i[id node_id parent_node_id name kind].freeze

  def subtree_files(folder)
    files = []
    frontier = [ folder.node_id ]
    seen = Set.new(frontier)
    MAX_DEPTH.times do
      break if frontier.empty?
      children = @user.nodes.present.where(parent_node_id: frontier).select(*WALK_COLUMNS).to_a
      frontier = []
      children.each do |node|
        next unless seen.add?(node.node_id)
        if node.file?
          files << node
        elsif node.dir?
          frontier << node.node_id
        end
      end
    end
    warn_if_truncated(frontier)
    files
  end

  # The inbox as whole Node records (see WALK_COLUMNS). One query, bounded by the inbox, and none
  # in the steady state when the inbox is empty.
  #
  # Order follows the walk, since `where(node_id: [...])` returns rows in adapter order. The inbox
  # order is the order of `filings`: it decides which files an abort leaves `:unavailable` and
  # which collision the scan door's flash names first. It does not decide which files a capped run
  # files: both caps are all-or-nothing.
  def full_records(light_nodes)
    return [] if light_nodes.empty?

    by_id = @user.nodes.present.where(node_id: light_nodes.map(&:node_id)).index_by(&:node_id)
    light_nodes.filter_map { |n| by_id[n.node_id] }
  end

  # Fires only when MAX_DEPTH ran out with directories still unexplored; a finished walk leaves
  # `frontier` empty.
  def warn_if_truncated(frontier)
    return if frontier.empty?

    Rails.logger.warn(
      "project intake hit MAX_DEPTH=#{MAX_DEPTH} for project=#{@project.slug}: " \
      "#{frontier.size} #{'directory'.pluralize(frontier.size)} left unvisited, sweep incomplete"
    )
  end

  # Create the missing attachment rows in one statement. Bulk, not a SELECT + INSERT per file,
  # which held SQLite's write lock across the loop (as Project::Attacher#attach_bundle explains).
  #
  # insert_all skips validations, so they hold by construction: role_for always answers a member of
  # ROLES, node_id comes from a nodes row, user and attachable are set here.
  #
  # Two layers with two jobs:
  #   1. The pluck-and-reject read keeps the ordinary case cheap: a sweep with nothing new sends no
  #      INSERT. It is not a concurrency guard.
  #   2. `unique_by:` on `index_file_attachments_uniqueness` makes the write correct when another
  #      writer lands the same tuple in the gap: the database skips the row. Name the index rather
  #      than leaving it unset, which would be an untargeted ON CONFLICT DO NOTHING that silently
  #      swallows a violation of any unique constraint this table later gains.
  def attach(files)
    return 0 if files.empty?

    existing = @project.file_attachments.where(node_id: files.map(&:node_id))
                       .pluck(:node_id).to_set
    rows = files.reject { |n| existing.include?(n.node_id) }.map do |node|
      { user_id: @user.id, attachable_type: "Project", attachable_id: @project.id,
        node_id: node.node_id, role: FileAttachment.role_for(node.name) }
    end
    return rows.size if rows.empty? || @dry_run

    FileAttachment.insert_all(rows, unique_by: :index_file_attachments_uniqueness)
    rows.size
  end

  # File each loose file. Answers one Filing per inbox file, in inbox order.
  #
  # FetchError is rescued around the whole loop, not per file in #place: it usually means the
  # library is unreachable, and per-file rescue would log N lines reading like N broken files
  # instead of one unmounted NAS.
  #
  # Sometimes a FetchError is about one file (an S3 source changed since the scan, or an ENOENT or
  # EACCES on a share move), so this can abort a file that would have moved. That is accepted: the
  # sweep is idempotent and :unavailable persists nothing, so the cost is a retry next sweep.
  #
  # `filings` holds one row per file #place answered, so `inbox[filings.size..]` is every file it
  # did not, including the one that raised. Rows already there are kept: those moves happened.
  def file_all(inbox)
    filings = []
    inbox.each { |node| filings << place(node) }
    filings
  rescue FileLayer::FetchError => e
    unreached = inbox[filings.size..]
    moved = filings.count(&:filed?)
    Rails.logger.warn(
      "Project::Intake: aborting sweep for #{@project.slug} — library unreachable " \
      "(#{e.class}: #{e.message}) — #{moved} #{'file'.pluralize(moved)} filed before it " \
      "stopped, #{unreached.size} left unavailable#{unreached_note(unreached)}"
    )
    filings + unreached.map { |node| Filing.new(name: node.name, folder: nil, skip: :unavailable) }
  end

  # Names the first three unreached files, so the log line says which files did not move, not
  # just how many.
  def unreached_note(unreached)
    return "" if unreached.empty?
    " (#{unreached.first(3).map { |n| n.name.inspect }.join(', ')}#{'...' if unreached.size > 3})"
  end

  # Move one file into its category folder, and answer the Filing that says what happened.
  #
  # It asks Project::Attacher#refusal_for first, and that is this method's most important line:
  # those rules are policy about where a file may move, and a door that reimplements or skips them
  # can gut a model's bundle folder while reporting success.
  #
  # FetchError is deliberately not rescued here; #file_all aborts the whole loop instead.
  #
  # :not_found and :unsupported stay split, unlike Project::Attacher#move's single :unavailable:
  # that one words a flash, while `skips` is read by an operator, for whom "never succeeds on
  # retry" (:unsupported) and "might" (:not_found) differ.
  #
  # InvalidName is rescued because a name Node::Move rejects can already be in `nodes` from a door
  # that never checked it (an ordinary long CJK name from a sync push is enough), and one unmovable
  # name must not abort the sweep. Bare ArgumentError stays out: a wider rescue turns real bugs
  # into silent skips.
  def place(node)
    # `within_own_folder: true`: this move stays inside the project's own folder, so
    # :attached_elsewhere does not apply (Project::Attacher#refusal_for says why).
    refusal = attach_policy.refusal_for(node, within_own_folder: true)
    return Filing.new(name: node.name, folder: nil, skip: refusal) if refusal

    dest = board_folder_for(node) || folder_for(node.name)
    # A board zip selected out of `other/` whose Gerber rule sends it back to `other` stays put;
    # otherwise the "move" onto its own parent is a no-op reported as a filing every sweep.
    if dest == Project::Folders::OTHER && node.parent_node_id != live_folder.node_id
      return Filing.new(name: node.name, folder: dest, skip: :already_filed)
    end

    # Before create_child! and Node::Move#to, so a dry run creates no folder and writes nothing.
    # It therefore cannot see a `:conflict` (detected inside Node::Move#to), so its answer is
    # optimistic where the destination already holds a same-named file. That is the price of
    # writing nothing, not a gap to close.
    return Filing.new(name: node.name, folder: dest) if @dry_run

    # Under the project's own folder node, never a path rebuilt from the slug: an adopted folder's
    # name need not be its slug, and a rebuilt path would mint a second `Projects/<slug>/` and
    # silently move the file into it. `create_child!` is find-or-create, so this stays idempotent.
    # It is also what keeps #place agreeing with .destination_for (§14f).
    target = Library::Folder.create_child!(@user, parent_node_id: live_folder.node_id,
                                                name: dest)
    Node::Move.new(node).to(parent_node_id: target.node_id)
    Filing.new(name: node.name, folder: dest)
  rescue Node::Move::Collision => e
    # :conflict, the same name Project::Attacher#move uses for the same condition.
    skip(node, :conflict, e, folder: dest)
  rescue FileLayer::NotFound => e
    skip(node, :not_found, e, folder: dest)
  rescue FileLayer::UnsupportedOperation => e
    skip(node, :unsupported, e, folder: dest)
  rescue Node::Move::InvalidName => e
    skip(node, :bad_name, e, folder: dest)
  end

  # Log one skipped file and answer its Filing. `folder:` is the destination #place had decided on
  # (for a :conflict, the occupied folder the flash names), nil if it failed before deciding.
  #
  # Warn, like every other recurring per-item skip in the library-scan family. Include e.message:
  # FileLayer::NotFound is raised with different messages for different causes.
  def skip(node, reason, error, folder:)
    at_root = node.parent_node_id == live_folder.node_id
    where = at_root ? "at the root" : "in #{Project::Folders::OTHER}/"
    Rails.logger.warn("Project::Intake: left #{node.name.inspect} #{where} of " \
                      "#{@project.slug} — #{error.class}: #{error.message}")
    Filing.new(name: node.name, folder:, skip: reason)
  end

  # What the last sweep did, written in one place: every path into this class ends in #call, so
  # the eager nudge, the recurring job, the Scan button and the rake task all record it by
  # construction.
  #
  # `update_columns`: no validation, no callback, no `updated_at` bump, which would make every
  # project look edited on Recent every sweep.
  #
  # Never on a dry run, and never on an attach-only pass (both callers sit below #call's
  # `unless @move` return). Stamped even when nothing moved: "swept at T, moved 0" is a fact.
  def record_sweep!(moved)
    return if @dry_run

    @project.update_columns(last_swept_at: Time.current, last_sweep_moves: moved)
  end

  # Memoized: #refusal_for runs per file and the object holds no per-file state.
  def attach_policy
    @attach_policy ||= Project::Attacher.new(@project)
  end
end
