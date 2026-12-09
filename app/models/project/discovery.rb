# A folder directly under the library's `Projects/` that no project claims becomes a project.
#
# A sweep over `nodes` rather than a hook per door: a folder can reach `Projects/` several ways
# with no funnel, and an unhooked door would silently skip the rule. `nodes` is populated by all
# three backends, so this covers every door, including future ones.
#
# It never touches the port: it writes projects rows and reads `nodes`. No mkdir, no move, no
# bytes, which keeps it identical on all three backends.
#
# Rules and reasoning: docs/invariants/project-intake.md.
class Project::Discovery
  # What one run did.
  #
  # `created` is this run's delta, so a steady-state sweep reports 0. `candidates` is how many
  # adoptable folders survived the filters, which makes :capped legible ("created 50 of 63").
  # There is deliberately no per-reason skip count: the dominant skip is "already claimed", the
  # steady state.
  #
  # `status` is :ok, :capped or :no_projects_folder; switch on it first. `candidates` and `cap`
  # are real values in every branch, so `candidates: 0` alone cannot tell "nothing to adopt" from
  # "nowhere to look".
  RunResult = Data.define(:created, :candidates, :status, :cap, :names) do
    # `names` is what this run created, in creation order, for a door with a user in front of it.
    # Defaulted so a result built without it reads as "created nothing" rather than raising.
    def initialize(created:, candidates:, status:, cap:, names: []) = super
  end

  # The ceiling on projects created in one run. Absolute, not a percentage: the intended first run
  # adopts 100% of what is there, so a percentage would guard against success.
  #
  # Two caps, as Project::Intake has two: the chunk_remote scan button runs a sweep inside a
  # browser request and must pass EAGER_MAX_PROJECTS. The recurring sweep and Library::ScanJob
  # use MAX_PROJECTS and finish what an eager run left.
  MAX_PROJECTS = 50
  EAGER_MAX_PROJECTS = 10

  # A bad override falls back rather than crashing the job. `Integer("-5")` succeeds, and a
  # negative reaches `first(-5)`, which raises inside a recurring job. Zero is refused too: it
  # would silently discover nothing, forever.
  def self.max_projects
    value = Integer(ENV.fetch("PROJECT_DISCOVERY_MAX", MAX_PROJECTS))
    value.positive? ? value : MAX_PROJECTS
  rescue ArgumentError, TypeError
    MAX_PROJECTS
  end

  def self.for_user(user:, cap: nil)
    cap ||= max_projects
    root = projects_root(user)
    return RunResult.new(created: 0, candidates: 0, status: :no_projects_folder, cap:) unless root

    candidates = adoptable(user, root)
    capped = candidates.size > cap

    created = []
    # One moment for the whole run: these folders were discovered together.
    now = Time.current
    # One tree for the whole run, built lazily on the first create: Library::Tree plucks in its
    # constructor, and the steady state (nothing created) must pay nothing.
    # project_discovery_test.rb pins zero tree plucks there.
    tree = nil
    candidates.first(cap).each do |node_id, name|
      tree ||= Library::Tree.new(user)
      # The folder may be claimed by a hand adoption since #adoptable listed it; the unique index
      # on (user_id, folder_node_id) then refuses this insert. Skipped, not raised: nobody is there
      # to read an error, and the rescue on the block lets later folders still be adopted.
      user.projects.create!(
        name:,
        # Not #ensure_slug's derivation: a collision or a blank would raise in a recurring job.
        slug: Project.available_slug(user, from: name),
        # The folder already exists; this claims it. Never call #ensure_library_folder! here, which
        # would mint `Projects/<slug>` as a side effect of looking.
        folder_node_id: node_id,
        # This sweep's own mark; nothing else writes it, so `discovered_at.present?` means "the
        # app made this".
        discovered_at: now,
        # Suggested once, here, from the files already in the folder, and never re-derived:
        # re-suggesting would silently rearrange a page the maker may have arranged. Part of the
        # create, so the project is never momentarily `other`.
        kind: Project::Kind.suggest_for(user:, folder_node_id: node_id, tree:)
      )
      created << name
    rescue ActiveRecord::RecordNotUnique
      next
    end

    RunResult.new(created: created.size, candidates: candidates.size,
                  status: capped ? :capped : :ok, cap:, names: created)
  end

  # Never mints `Projects/`: that would create it on every library that has none, as a side
  # effect of looking. A user with no Projects/ folder is simply not swept.
  #
  # `parent_node_id: nil` is the library root.
  def self.projects_root(user)
    user.nodes.present.find_by(parent_node_id: nil, name: Project::Folders::ROOT,
                               kind: "dir")
  end
  private_class_method :projects_root

  # May a folder with this name become a project? The one definition, shared by the sweep, the
  # adoption door and the folder view's menu gate, so the control never offers what the door
  # refuses.
  #
  # The dot rule exists for `.git`, the one skip that keeps its node (§14b): without it a
  # repository at the Projects/ root becomes a project titled ".git". A blank name is refused for
  # the adoption door, which would otherwise hit Project's presence validation; note
  # `nil.to_s.start_with?(".")` is false, so the dot rule alone would accept nil.
  def self.adoptable_name?(name) = name.to_s.present? && !name.to_s.start_with?(".")

  # Every folder this sweep owns by position, adopted or not yet, uncapped: [[node_id, name], ...]
  # ordered by node_id so a capped run is reproducible. Public because Model::Intake.claimed_folders
  # asks it, so the model catalog treats "will be adopted" as claimed and never makes a folder both
  # a project and a model.
  #
  # Anything that decides what this sweep will ever adopt belongs here (depth, the dot rule, any
  # later refusal), so the catalog follows it instead of keeping a second copy. Uncapped on
  # purpose: a cap here reopens that hole.
  def self.positional_claims(user, root: projects_root(user))
    return [] unless root

    # Direct children only: `Projects/desk-lamp/models/` is a category subfolder, and adopting it
    # would make a project inside a project. Dot-folders are skipped via `.adoptable_name?`.
    user.nodes.present
        .where(parent_node_id: root.node_id, kind: "dir")
        .order(:node_id)
        .pluck(:node_id, :name)
        .select { |_node_id, name| adoptable_name?(name) }
  end

  # [[node_id, name], ...] in deterministic order, so the next capped run continues where this one
  # stopped.
  def self.adoptable(user, root)
    # Unscoped, and that is the entire dismissal mechanism: an archived project keeps its
    # folder_node_id and so still claims the folder. Filtering archived rows here would bring a
    # dismissed folder back. The row is the memory.
    claimed = user.projects.where.not(folder_node_id: nil).pluck(:folder_node_id).to_set

    positional_claims(user, root:).reject { |node_id, _name| claimed.include?(node_id) }
  end
  private_class_method :adoptable
end
