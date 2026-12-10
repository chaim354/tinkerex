# The per-user sweep and its two caps: Project::Intake's entry points (.for_user, .for_node,
# .for_project), the count both caps are taken against (.inbox_count), and the caps themselves.
# The instance that sweeps one project is Project::Intake itself; the rules are
# docs/invariants/project-intake.md's.
module Project::Intake::Run
  extend ActiveSupport::Concern

  # What one user's whole intake run did. The cap is a property of the run, so its refusal lives
  # here rather than on Result: a single project cannot know whether the run is implausible.
  RunResult = Data.define(:results, :status, :inbox_total, :cap)

  # Two caps, deliberately not one; do not collapse them. MAX_MOVES bounds churn in an unattended
  # periodic run (.for_user) nobody is waiting on. EAGER_MAX_MOVES bounds latency in .for_node, the
  # one entry point that runs inside a web request, where a backlog of loose files would otherwise
  # stall an upload's response.
  MAX_MOVES = 500

  # Over this cap a project still attaches, and the periodic sweep files the backlog later: it
  # fails toward slow, never wrong. Tunable per deployment via PROJECT_ORGANIZE_EAGER_MAX_MOVES.
  EAGER_MAX_MOVES = 25

  # The S3 default: FileLayer::S3#move is three sequential network calls per file (HEAD, COPY,
  # DELETE), so 25 moves would hold a request for many seconds.
  #
  # It keys on the adapter's class, which is safe here because this is a threshold, not a gate: an
  # unrecognized backend falls through to 25 and is merely slower, never silently skipped (§14b).
  EAGER_MAX_MOVES_S3 = 5

  class_methods do
    # Whether a file in a project's `other/` is re-sorted: its extension now has a rule naming
    # another folder, so its place in `other/` was the app's own earlier "don't know".
    #
    # By name alone, here and in #call's selection, so the caps count exactly the set #call files.
    # A `.zip` is never opened to decide; #place may still send a selected board zip to pcb/.
    def resortable?(rules, name)
      rules.fetch(Project::Folders.ext_of(name), Project::Folders::OTHER) !=
        Project::Folders::OTHER
    end

    # How many files a sweep of these project folders would file: the loose files at their roots
    # plus the .resortable? ones directly inside their `other/`. .for_user and .for_node take their
    # caps against this before the first move. The rules are read only when some `other/` holds a
    # file, so a library with no `other/` folders pays the root count and one more query.
    def inbox_count(user, folder_node_ids)
      loose = user.nodes.present.where(kind: "file", parent_node_id: folder_node_ids).count
      others = user.nodes.present.where(kind: "dir", name: Project::Folders::OTHER,
                                        parent_node_id: folder_node_ids).select(:node_id)
      names = user.nodes.present.where(kind: "file", parent_node_id: others).pluck(:name)
      return loose if names.empty?

      rules = FilingRule::Lookup.for(user)
      loose + names.count { |name| resortable?(rules, name) }
    end

    def for_project(project, dry_run: false, move: true)
      new(project, dry_run:, move:).call
    end

    # Sweep every one of this user's projects that has a folder, under one shared cap.
    #
    # The cap is absolute, not a percentage: the intended first run files 100% of what is at the
    # roots, so a percentage would guard against success. It is per run, not per project, because
    # the churn one run produces is what matters.
    #
    # Over the cap, attach still runs: it writes rows and moves no bytes.
    #
    # A cap trip answers a status and does not raise: it is an expected outcome, and on share/s3
    # this runs at the end of Library::ScanJob, where a raise would fail a job whose scan already
    # committed. A malformed cap does raise (see .max_moves).
    #
    # It bounds volume, not correctness: a move keeps the node_id, so attachments, BOM links and
    # tags survive, and the move is reversible.
    def for_user(user:, dry_run: false, cap: nil)
      cap ||= max_moves
      projects = user.projects.where.not(folder_node_id: nil).to_a

      # One count for the whole run's inbox, taken before the first move. Keep this the only
      # RunResult.new in the method: a separate empty-projects shortcut would disagree with this
      # path on `status` under a negative cap. The empty case already costs no SQL.
      inbox_total = inbox_count(user, projects.map(&:folder_node_id))

      # A dry run never refuses — seeing this number is the entire reason to run one.
      refused = !dry_run && inbox_total > cap
      # One nudge for the whole user sweep: each project's batch joins this one.
      results = Library::Broadcast.batch(user) do
        projects.map do |project|
          [ project, for_project(project, dry_run:, move: !refused) ]
        end
      end

      RunResult.new(results:, status: refused ? :refused_too_many_moves : :ok, inbox_total:, cap:)
    end

    # Intake for the project that owns one node: the eager nudge's entry point, so an upload into a
    # project folder files itself now rather than at the next sweep. Answers nil when the node is
    # under no project folder, and a Result with status :no_folder when the owning project's folder
    # is tombstoned; a caller checking only `nil?` misreads the second.
    #
    # It sweeps the whole owning project, so there is no second, single-file copy of the policy.
    #
    # Its cap is EAGER_MAX_MOVES against this project's own inbox, re-checked on every call, so a
    # project over the cap stays refused across repeated uploads. It says nothing about
    # .for_user's run total: the two caps guard different resources, and computing the run total
    # here would scan every project on every upload.
    #
    # It acts as the node's own user, so `node` must be a whole row: a partial select without
    # `user_id` raises on `node.user`.
    def for_node(node)
      project = owning_project(node)
      return nil unless project

      inbox = inbox_count(node.user, [ project.folder_node_id ])
      cap = eager_max_moves
      if inbox > cap
        Rails.logger.warn("Project::Intake: attaching but NOT filing #{project.slug} — " \
                          "#{inbox} files to file is over the #{cap}-file eager cap. The periodic " \
                          "sweep will file the rest on its own schedule; raise " \
                          "PROJECT_ORGANIZE_EAGER_MAX_MOVES to file more inline.")
      end
      for_project(project, move: inbox <= cap)
    end

    # Read per call, never frozen at boot: the refusal's log line names this variable as the way
    # out, and a boot-time value would make that advice false in a running process.
    #
    # Integer() raises, uncaught, on a non-numeric value, on purpose: a malformed cap is a
    # configuration error that should be loud. Beware a zero-padded value parses as octal
    # (`Integer("0500") => 320`).
    def max_moves
      Integer(ENV.fetch("PROJECT_ORGANIZE_MAX_MOVES", MAX_MOVES.to_s))
    end

    # The same mechanics as .max_moves. Each cap reads only its own variable;
    # project_intake_test.rb pins their independence. Named "eager", not "sync", which here means
    # the chunk backend (Capabilities#syncable?). The default is backend-aware; an ENV override
    # wins on every backend.
    def eager_max_moves
      default = FileLayer.current.is_a?(FileLayer::S3) ? EAGER_MAX_MOVES_S3 : EAGER_MAX_MOVES
      Integer(ENV.fetch("PROJECT_ORGANIZE_EAGER_MAX_MOVES", default.to_s))
    end
  end
end
