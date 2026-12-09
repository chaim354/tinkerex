# Make the model catalog agree with what is in the library: every model-role file belongs to a
# model, and which model is decided by the nearest shelf above it (docs/invariants/model-intake.md).
#
# A sweep rather than a hook on every write: a file reaches the library by many doors with no
# funnel, and a hook per door would silently miss the next one. Reading `nodes`, which every
# backend populates, covers every door.
#
# It never touches the port: database rows only, so it is identical on every backend.
class Model::Intake
  # The classification, before anything is written. `owners` maps a file node_id to the key of the
  # model that claims it; a key is a dir node_id (a folder model) or a file node_id (a one-file
  # model). `model_keys` is the keys at least one model-role file maps to, which is what stops a
  # stray PDF on a shelf from becoming a model. `owners` is not the whole subtree: .classify's
  # three filters decide which files join. `dir_keys` remembers which keys are folders.
  # `names` carries every file's name so the sweep derives roles without a second query.
  Plan = Data.define(:owners, :model_keys, :dir_keys, :titles, :names, :skips) do
    def files_for(key) = owners.select { |_file, owner| owner == key }.keys
  end

  MODEL_ROLE = "model".freeze

  # Roles a model does not claim, even inside its own folder. A denylist, not an allowlist, on
  # purpose: a new role joins models by default rather than being dropped silently. So a new role
  # that is a 2D job or a document must be added here with the role. Membership is pinned against
  # ROLES (model_intake_classify_test.rb), so a typo cannot filter nothing.
  #
  # The line is "is this the model, or its own artefact". `vector`, `laser` and `cnc_design` are 2D
  # cut jobs that merely share a folder; `code` is firmware or scripts; `gcode` is sliced output;
  # `document` and `spreadsheet` are about the model, not part of it. What stays is everything a
  # mesh needs or came from, including `other`, where an .obj's .mtl lands (dropping it would ship
  # a mesh that renders untextured).
  EXCLUDED_ROLES = %w[cnc_design code document gcode laser spreadsheet vector].freeze

  # The shelves are built in. A shelf is a folder that is not itself a model: a model-role file
  # directly on one is its own model, and each of its subfolders is one model.
  #
  # `*` (every top-level folder is a shelf) is easy to read as redundant next to `""`, and removing
  # it breaks the headline case: with `""` alone each top-level folder becomes one model holding its
  # whole subtree. `Projects/*/models` is still needed: it is the nearer shelf inside `models/`.
  SHELVES = [ "", "*", "Models", "Projects/*/models" ].freeze
  # A whole segment may be this and nothing else.
  WILDCARD = "*".freeze

  # Does `pattern` name `path`? Both are "" for the library root, segments joined by "/".
  # A "*" segment matches exactly one segment -- never zero, never several.
  def self.shelf_matches?(pattern, path)
    ps = pattern.to_s.split("/")
    xs = path.to_s.split("/")
    return false unless ps.size == xs.size

    ps.zip(xs).all? { |p, x| p == WILDCARD || p == x }
  end

  # What one run did. `status` is :ok or :capped, so a caller can tell "catalogued" from "there is
  # more than one run will do". `attached` is this run's delta, not the total, so a steady-state
  # sweep reports 0.
  RunResult = Data.define(:created, :attached, :skipped, :status, :cap)

  # The ceiling on models created in one unattended run. Absolute, not a percentage: the intended
  # first run catalogues 100% of what is there (see Project::Intake::MAX_MOVES).
  #
  # Deliberately no second, smaller cap: nothing in a web request sweeps (an unpack only enqueues
  # ModelIntakeJob). An in-request sweep, if ever added, needs its own cap (§14f).
  MAX_MODELS = 200

  # A bad override falls back to the default rather than crashing the job. `Integer("-5")`
  # succeeds, and a negative would raise in `todo.first` deep in a recurring job; zero would
  # silently catalogue nothing forever.
  def self.max_models
    value = Integer(ENV.fetch("MODEL_CATALOG_MAX_MODELS", MAX_MODELS))
    value.positive? ? value : MAX_MODELS
  rescue ArgumentError, TypeError
    MAX_MODELS
  end

  def self.for_user(user:, cap: nil)
    cap ||= max_models
    plan = classify(user)

    claimed = claimed_folders(user, plan.model_keys)
    # Dropped before `existing` is looked up, so a claimed key has no model in the index and
    # attach_all leaves its files alone too (§14k). An auto model over a now-claimed folder stops
    # accreting; removing it is Model::Intake::Prune's job.
    keys = plan.model_keys.reject { |k| claimed.include?(k) }
    existing = user.models.where(auto_node_id: keys).index_by(&:auto_node_id)

    # Deterministic order, so a capped run is reproducible and the next run continues where it
    # stopped.
    todo = keys.reject { |k| existing.key?(k) }.sort
    capped = todo.size > cap
    todo = todo.first(cap)

    created = 0
    todo.each do |key|
      model = user.models.create!(
        # fetch without a default, deliberately: `classify` always writes a title for a key, and
        # `fetch(key, key)` would turn a future bug into a model titled with a node id.
        title: plan.titles.fetch(key),
        origin: "auto",
        auto_node_id: key,
        # A dir key is already the model's folder. Never call ensure_library_folder! here: it would
        # mint Models/<slug> per model as a side effect of looking (§14k).
        folder_node_id: plan.dir_keys.include?(key) ? key : nil
      )
      existing[key] = model
      created += 1
    end

    attached = attach_all(user, plan, existing)
    RunResult.new(created:, attached:, skipped: plan.skips.size,
                  status: capped ? :capped : :ok, cap:)
  end

  # Public because Model::Intake::Prune must ask the same question this sweep asks.
  #
  # Folders that are someone else's already: look, do not take. Three claimants:
  #
  #   an import-origin model: a folder the user imported into is that model's;
  #   a project: a project's folder is a build, not a print. `*` makes `Projects` a shelf, so
  #     without this a project folder would become one model holding its whole tree;
  #   discovery, by position: a folder Project::Discovery will adopt is the project's before the
  #     row exists, whatever order the two sweeps run in (discovery is capped, and on chunk_remote
  #     the schedules are independent). This never creates a model over such a folder; an auto
  #     row already there stops accreting and survives until `rake models:prune` or adoption.
  #
  # Each asks the claimant rather than re-testing a path, which keeps Project::Discovery's policy
  # in one place.
  #
  # The row queries are unscoped on status: an archived project still claims its folder, and
  # filtering it out is how a dismissed thing comes back. The positional reader costs two more
  # queries, constant in N.
  def self.claimed_folders(user, model_keys)
    user.models.where(origin: "import").where(folder_node_id: model_keys)
        .pluck(:folder_node_id)
        .concat(user.projects.where(folder_node_id: model_keys).pluck(:folder_node_id))
        .concat(Project::Discovery.positional_claims(user).map(&:first))
        .to_set
  end

  # One pluck, then one statement for what is missing: never one query per file, and never a write
  # when nothing is missing.
  #
  #   The pluck-and-reject is what makes a sweep over an unchanged library write nothing (on SQLite
  #   a no-op INSERT still takes the single write lock). The count stays constant in N
  #   (model_intake_test.rb pins both). It is not a concurrency guard.
  #
  #   `unique_by:`, naming the uniqueness index, is: a pair another writer lands in the gap is
  #   skipped by the database rather than raised, and only on that index.
  #
  # The explicit timestamps use the app's clock; without them insert_all fills both from the
  # database's.
  def self.attach_all(user, plan, models)
    pairs = plan.owners.filter_map do |file_id, key|
      model = models[key]
      next unless model
      next if model.dismissed_at.present?

      [ model.id, file_id ]
    end
    return 0 if pairs.empty?

    have = FileAttachment.where(user_id: user.id, attachable_type: "Model",
                                       attachable_id: pairs.map(&:first).uniq)
                                .pluck(:attachable_id, :node_id).to_set
    now  = Time.current
    rows = pairs.reject { |pair| have.include?(pair) }.map do |model_id, file_id|
      { user_id: user.id, attachable_type: "Model", attachable_id: model_id,
        node_id: file_id, role: FileAttachment.role_for(plan.names[file_id]), position: 0,
        created_at: now, updated_at: now }
    end
    return 0 if rows.empty?

    result = FileAttachment.insert_all(
      rows, unique_by: %i[user_id attachable_type attachable_id node_id]
    )
    result.rows.size
  end
  private_class_method :attach_all

  # Pure: reads `nodes` only, writes nothing, and is the whole rule. `patterns:` is SHELVES in
  # production; a test passes its own so a fixture can hold a file with no shelf above it.
  def self.classify(user, patterns: SHELVES)
    tree    = Library::Tree.new(user)
    shelves = shelf_dir_ids(tree, patterns, user)

    owners  = {}
    titles  = {}
    names   = {}
    parents = {}
    skips   = []
    model_keys = Set.new
    dir_keys   = Set.new
    # Dirs that directly hold a model-role file, collected in this same pass so the sweep stays
    # constant in query count (§14k).
    model_dirs = Set.new

    user.nodes.present.where(kind: "file")
        .pluck(:node_id, :name, :parent_node_id).each do |node_id, name, parent_id|
      model_role = FileAttachment.role_for(name) == MODEL_ROLE
      model_dirs << parent_id if model_role

      key, title = owner_key(tree, shelves, node_id:, name:, parent_id:)
      if key.nil?
        skips << [ node_id, :no_shelf ]
        next
      end

      owners[node_id] = key
      titles[key] = title
      names[node_id] = name
      parents[node_id] = parent_id
      dir_keys << key if tree.dir?(key)
      model_keys << key if model_role
    end

    # Three filters:
    # 1. A key nothing model-role claims is not a model, so neither it nor the files under it are
    #    in the plan (a `notes.pdf` loose on a shelf becomes nothing).
    # 2. A file joins only from a folder that is part of the model: the model's own folder, or one
    #    that itself holds one of the model's meshes. `parent == key` is load-bearing and not
    #    implied by the other arm: `Kit/notes.pdf` beside `Kit/stl/part.stl` has no mesh in its
    #    folder. (A one-file model's key is the file, so the model_dirs arm covers it.)
    # 3. EXCLUDED_ROLES (see the constant).
    # Without 2 and 3 a folder model claims its entire subtree with every role.
    owners.select! do |file_id, key|
      next false unless model_keys.include?(key)

      parent = parents[file_id]
      next false unless parent == key || model_dirs.include?(parent)

      !EXCLUDED_ROLES.include?(FileAttachment.role_for(names[file_id]))
    end
    Plan.new(owners:, model_keys: model_keys.to_a, dir_keys:, titles:, names:, skips:)
  end

  # Which dir node_ids (plus nil, the library root) the shelf patterns name.
  def self.shelf_dir_ids(tree, patterns, user)
    ids = Set.new
    ids << nil if patterns.any? { |p| shelf_matches?(p, "") }
    user.nodes.present.where(kind: "dir").pluck(:node_id).each do |dir_id|
      path = tree.path_for(dir_id)
      next if path.nil?

      ids << dir_id if patterns.any? { |p| shelf_matches?(p, path) }
    end
    ids
  end
  private_class_method :shelf_dir_ids

  # The rule itself. Walk up to the nearest shelf: a direct child of one is its own model, and
  # anything deeper belongs to the shelf's direct child folder on the way down. Returns
  # [key, title], or [nil, nil] when no ancestor is a shelf.
  def self.owner_key(tree, shelves, node_id:, name:, parent_id:)
    chain = tree.ancestors_of(parent_id)
    return [ nil, nil ] if chain.nil?

    index = chain.index { |dir_id| shelves.include?(dir_id) }
    return [ nil, nil ] if index.nil?

    # index 0 means the shelf is the file's own parent, so the file is its own model. Otherwise the
    # model is the dir one step below the shelf.
    return [ node_id, File.basename(name.to_s, ".*") ] if index.zero?

    dir_id = chain[index - 1]
    [ dir_id, tree.path_for(dir_id).to_s.split("/").last ]
  end
  private_class_method :owner_key
end
