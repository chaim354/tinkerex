# frozen_string_literal: true

# Builds `docs/reference/schema-map.html`: one self-contained page showing every table, column and
# relationship across all four databases. `bin/rails schema:map` regenerates it, and
# `test/schema_map_test.rb` goes red when the checked-in page no longer matches, so the map cannot
# quietly describe a schema that has moved on.
#
# The map has two halves and only one is derived.
#
#   Derived  — tables, columns, types, nullability, defaults, indexes and foreign-key constraints,
#              parsed out of the schema dumps, so a migration carries them for free.
#   Authored — the structural relationships (EDGES) and the layout (LAYOUT). These cannot be
#              derived: the schema joins the file layer by bare string (every arrow into
#              `nodes.node_id`) with no constraint anywhere, which is the fact the map exists to
#              show.
#
# What `problems` catches, on every leg:
#   * an edge naming a table or column that no longer exists;
#   * an edge drawn as a database foreign key that isn't one;
#   * an edge drawn as app-level that the database does enforce;
#   * a real `add_foreign_key` nobody drew;
#   * a table absent from LAYOUT, or a LAYOUT entry naming a table that no longer exists;
#   * a reference nobody classified. Every `*_id` column of the primary schema but `user_id` is
#     drawn in EDGES or listed in NOT_EDGES with its reason, exactly one (`classification_problems`).
#     test/models/structural_orphan_test.rb derives its cases from EDGES, so this completeness also
#     keeps that test complete.
#
# What nothing here catches:
#   * a reference whose column name does not end in `_id`. Name a new reference `*_id` (a node id
#     `node_id` or `*_node_id`) and the rule asks about it for free;
#   * a new target of a polymorphic pair EDGES already draws (`taskable_id` naming a third type);
#   * an arrow to the wrong target: the rule asks that a column be classified, not that the
#     classification be true.
module SchemaMap
  # The four databases (§4: Solid Queue/Cache/Cable each get their own).
  SOURCES = {
    "primary" => "db/schema.rb",
    "queue"   => "db/queue_schema.rb",
    "cache"   => "db/cache_schema.rb",
    "cable"   => "db/cable_schema.rb"
  }.freeze

  OUTPUT   = "docs/reference/schema-map.html"
  TEMPLATE = "lib/schema_map/template.html"

  # Left-to-right columns on the canvas, grouped architecturally: accounts and the file layer on the
  # left, the maker layer in the middle, Rails' plumbing and the separate databases on the right, so
  # most arrows run leftwards into `users` and `nodes`. A new table must be placed here (`problems`
  # refuses otherwise) because only a person can say where it belongs.
  LAYOUT = [
    { "label" => "Accounts & devices", "group" => "sync",
      "tables" => %w[users devices user_identities] },
    # `nodes` is the maker app's catalog on every backend (share and s3 index into it; chunk_remote
    # mirrors a remote changelog into it). The sync engine's own tables live in the sync server's
    # database, so this map has nothing to place for them.
    { "label" => "File layer", "group" => "sync",
      "tables" => %w[nodes] },
    # chunk_remote's local mirror of the sync server's manifests. Its `version_id` names a version in
    # that server's database, so it is listed in NOT_EDGES rather than drawn.
    { "label" => "Remote sync mirror", "group" => "sync",
      "tables" => %w[remote_manifest_chunks] },
    # `repo_edits` and `file_links` sit here rather than with the projects: each is a row about a
    # file, keyed on `nodes.node_id` (file_links at both ends), and names no project.
    { "label" => "Files ↔ maker", "group" => "maker",
      "tables" => %w[file_attachments previews notes addon_files
                     addon_states addon_state_revisions repo_edits
                     file_links stack_exclusions] },
    { "label" => "Library", "group" => "maker",
      "tables" => %w[items collection_items collections taggings
                     tags tasks pins] },
    { "label" => "Models & projects", "group" => "maker",
      "tables" => %w[models print_runs projects build_log_entries
                     sheets shelves shelf_groups filing_rules
                     connections project_blocks releases release_files
                     calculations] },
    { "label" => "Inventory & BOM", "group" => "maker",
      "tables" => %w[boms bom_lines inventory_items
                     inventory_transactions suppliers locations] },
    { "label" => "Rails plumbing", "group" => "rails",
      "tables" => %w[action_text_rich_texts active_storage_attachments active_storage_blobs
                     active_storage_variant_records] },
    { "label" => "Deployment settings", "group" => "ops",
      "tables" => %w[settings] },
    { "label" => "Queue database", "group" => "ops", "sub" => "separate DB",
      "tables" => %w[solid_queue_jobs solid_queue_ready_executions
                     solid_queue_claimed_executions solid_queue_scheduled_executions
                     solid_queue_blocked_executions solid_queue_failed_executions
                     solid_queue_recurring_executions] },
    { "label" => "Queue support · Cache · Cable", "group" => "ops", "sub" => "separate DBs",
      "tables" => %w[solid_queue_processes solid_queue_recurring_tasks solid_queue_semaphores
                     solid_queue_pauses solid_cache_entries solid_cable_messages] }
  ].freeze

  # [source, target, kind, label]. `fk` = enforced by the database, `app` = the application keeps
  # it and nothing else does, `poly` = one arm of a polymorphic pair. The `user_id` ownership
  # edges are not here: they are derived below, because every one of them is the same edge.
  EDGES = [
    # --- the file layer -----------------------------------------------------------
    #
    # `nodes.current_version_id` is a column but not an edge: NOT_EDGES says why.
    [ "nodes.parent_node_id",            "nodes.node_id",               "app", "child of" ],
    # A trash row names the entry it went into: its own node_id on the node a delete was asked for,
    # that node's on everything that travelled with it, NULL on a live row and on a scan tombstone.
    # Share and s3 only (chunk_remote's trash is the sync server's). Soft like every arrow into
    # `nodes`: it records membership, so a member still names its entry after the purge took the bytes.
    [ "nodes.trash_root_node_id",        "nodes.node_id",               "app", "trashed with" ],
    # --- the maker layer's grip on the file layer: every one a bare string, §14a ---
    [ "file_attachments.node_id",    "nodes.node_id",       "app", "attaches" ],
    [ "previews.node_id",            "nodes.node_id",       "app", "depicts" ],
    # `file_attachments.version_id` and `previews.version_id` are deliberately not drawn: each is a
    # content token, not a join (NOT_EDGES).
    [ "notes.node_id",               "nodes.node_id",       "app", "note on" ],
    # Two edges from one table, because a link is a statement about a pair: both ends are bare-string
    # `nodes.node_id` references, which is what this map exists to show.
    [ "file_links.from_node_id", "nodes.node_id", "app", "links from" ],
    [ "file_links.to_node_id",   "nodes.node_id", "app", "links to" ],
    [ "items.primary_node_id",       "nodes.node_id",       "app", "primary file" ],
    [ "models.cover_node_id",        "nodes.node_id",       "app", "cover" ],
    [ "models.folder_node_id",       "nodes.node_id",       "app", "bundle dir" ],
    # Model::Intake keys an auto-catalogued model on the node it came from: a dir for a folder
    # model, a file for a one-file model, which is why it points at `nodes.node_id` and not a kind.
    [ "models.auto_node_id",         "nodes.node_id",       "app", "catalogued from" ],
    [ "projects.cover_node_id",      "nodes.node_id",       "app", "cover" ],
    [ "projects.folder_node_id",     "nodes.node_id",       "app", "Projects/<slug>" ],
    [ "bom_lines.node_id",           "nodes.node_id",       "app", "part file" ],
    [ "addon_files.node_id",         "nodes.node_id",       "app", "output" ],
    # A pending edit names two nodes, neither a constraint: the file written and the repository root
    # the ancestor walk landed on. Bare strings, because a tombstone outliving its row is the design
    # (§14a). The row is a hint, never an authority: the commit box asks git (app/models/repo_edit.rb).
    [ "repo_edits.node_id",           "nodes.node_id",      "app", "edited" ],
    [ "repo_edits.repo_root_node_id", "nodes.node_id",      "app", "pending in" ],
    # A release records a reference, never bytes: one row per file naming the node and the content
    # token at release time. Soft: a file deleted after a release keeps its row, and the page says so.
    [ "release_files.node_id",        "nodes.node_id",      "app", "released file" ],
    # The repository a release's tag was verified in, a dir node written by Release::Snapshot only
    # when the tag resolved there. Soft like every arrow into `nodes`.
    [ "releases.repo_node_id",        "nodes.node_id",      "app", "tagged in" ],
    # An image block points at the picture it shows, softly: the file can be deleted later, and the
    # block keeps its row and renders nothing rather than being swept.
    [ "project_blocks.node_id",       "nodes.node_id",      "app", "pictures" ],
    [ "pins.node_id",                 "nodes.node_id",      "app", "pins" ],
    # A file pulled out of its version stack. Soft: a tombstoned file keeps its row through the grace
    # window (StackExclusion).
    [ "stack_exclusions.node_id",     "nodes.node_id",      "app", "pulled out of a stack" ],
    # --- maker layer internals ----------------------------------------------------
    [ "boms.project_id",                        "projects.id",        "app", "BOM for" ],
    [ "bom_lines.bom_id",                       "boms.id",            "app", "line of" ],
    [ "bom_lines.inventory_item_id",            "inventory_items.id", "app", "stocked as" ],
    [ "bom_lines.supplier_id",                  "suppliers.id",       "app", "buy from" ],
    [ "build_log_entries.project_id",           "projects.id",        "app", "logs" ],
    [ "sheets.project_id",                      "projects.id",        "app", "sheet of" ],
    [ "connections.project_id",                 "projects.id",        "app", "wired in" ],
    # A saved calculation is meaningless without its project, so Project's `dependent: :destroy`
    # takes it (structural_orphan_test.rb).
    [ "calculations.project_id",                "projects.id",        "app", "worked out for" ],
    # A content block's project pointer is structural (Project's `dependent: :destroy`, checked by
    # structural_orphan_test.rb). Its node pointer, above, is soft: a tombstoned picture leaves the
    # row alone, which is why that one is drawn but not a structural case (the orphan guard derives
    # its set from edges whose parent is a real `.id`).
    [ "project_blocks.project_id",              "projects.id",        "app", "placed on" ],
    [ "releases.project_id",                    "projects.id",        "app", "released from" ],
    [ "releases.bom_id",                        "boms.id",            "app", "BOM revision recorded" ],
    [ "release_files.release_id",               "releases.id",        "app", "file of" ],
    [ "collection_items.collection_id",         "collections.id",     "app", "in" ],
    [ "collection_items.item_id",               "items.id",           "app", "holds" ],
    [ "inventory_items.location_id",            "locations.id",       "app", "stored at" ],
    [ "inventory_items.supplier_id",            "suppliers.id",       "app", "bought from" ],
    [ "inventory_transactions.inventory_item_id", "inventory_items.id", "app", "moves" ],
    [ "inventory_transactions.project_id",      "projects.id",        "app", "consumed by" ],
    [ "locations.parent_id",                    "locations.id",       "app", "inside" ],
    [ "print_runs.model_id",                    "models.id",          "app", "print of" ],
    # Display only, so the group's `dependent: :nullify` leaves the shelf standing; the folder name a
    # shelf joins FilingRule by is a string, not an edge.
    [ "shelves.shelf_group_id",                 "shelf_groups.id",    "app", "in group" ],
    [ "taggings.tag_id",                        "tags.id",            "app", "tag" ],
    [ "addon_files.addon_state_id",             "addon_states.id",    "fk",  "saved by" ],
    [ "addon_state_revisions.addon_state_id",   "addon_states.id",    "fk",  "history of" ],
    # --- polymorphic: one edge per concrete target the pair can name ---------------
    [ "file_attachments.attachable_id", "projects.id",          "poly", "attachable" ],
    [ "file_attachments.attachable_id", "items.id",             "poly", "attachable" ],
    [ "file_attachments.attachable_id", "build_log_entries.id", "poly", "attachable" ],
    [ "file_attachments.attachable_id", "models.id",            "poly", "attachable" ],
    [ "taggings.taggable_id",           "items.id",             "poly", "taggable" ],
    [ "taggings.taggable_id",           "models.id",            "poly", "taggable" ],
    [ "tasks.taskable_id",              "projects.id",          "poly", "taskable" ],
    [ "tasks.taskable_id",              "items.id",             "poly", "taskable" ],
    # Rich text is text-only on the server (TextOnlyRichText, §15), so an ActionText body
    # carries no Active Storage attachment: `previews` is the only record an attachment
    # ever names, via has_one_attached :asset.
    [ "action_text_rich_texts.record_id",     "notes.id",             "poly", "body" ],
    [ "action_text_rich_texts.record_id",     "build_log_entries.id", "poly", "body" ],
    [ "action_text_rich_texts.record_id",     "releases.id",          "poly", "notes" ],
    [ "active_storage_attachments.record_id", "previews.id",          "poly", "asset" ],
    # --- Rails plumbing -----------------------------------------------------------
    [ "active_storage_attachments.blob_id",     "active_storage_blobs.id", "fk", "bytes" ],
    [ "active_storage_variant_records.blob_id", "active_storage_blobs.id", "fk", "variant of" ],
    # --- Solid Queue, in its own database -----------------------------------------
    [ "solid_queue_ready_executions.job_id",     "solid_queue_jobs.id", "fk", "ready" ],
    [ "solid_queue_claimed_executions.job_id",   "solid_queue_jobs.id", "fk", "claimed" ],
    [ "solid_queue_blocked_executions.job_id",   "solid_queue_jobs.id", "fk", "blocked" ],
    [ "solid_queue_failed_executions.job_id",    "solid_queue_jobs.id", "fk", "failed" ],
    [ "solid_queue_scheduled_executions.job_id", "solid_queue_jobs.id", "fk", "scheduled" ],
    [ "solid_queue_recurring_executions.job_id", "solid_queue_jobs.id", "fk", "recurring" ],
    [ "solid_queue_claimed_executions.process_id", "solid_queue_processes.id",        "app", "worker" ],
    [ "solid_queue_processes.supervisor_id",       "solid_queue_processes.id",        "app", "supervised by" ],
    [ "solid_queue_recurring_executions.task_key", "solid_queue_recurring_tasks.key", "app", "task" ]
  ].freeze

  # The `*_id` columns of the primary schema that are deliberately not joins, each with the reason an
  # arrow would be wrong. `classification_problems` asks every such column but `user_id` to be drawn
  # in EDGES or listed here, exactly one, so a new `*_id` column cannot pass unclassified. Listing is
  # the deliberate answer, never the convenient one: a structural pointer belongs in EDGES, where
  # test/models/structural_orphan_test.rb then demands its `dependent:` decision.
  NOT_EDGES = {
    "nodes.node_id" =>
      "a KEY, not a reference: the file layer's stable identity, which every arrow into `nodes` " \
      "lands on",
    "nodes.current_version_id" =>
      "a version id from the SYNC SERVER's `versions` table (chunk_remote only), which this " \
      "database does not have: an arrow would claim a join that cannot be made locally",
    "remote_manifest_chunks.version_id" =>
      "the same sync-server version id, naming the version a mirrored manifest belongs to: there " \
      "is no `versions` row here to point at",
    "devices.sync_device_id" =>
      "a device id from the SYNC SERVER's own `devices` table (chunk_remote only; pentest H1b), the " \
      "sibling a revoke must one day name there: the local `devices` row it sits on is not it",
    "previews.version_id" =>
      "FileLayer::FileInfo#content_token under the name it kept from before that port: a version " \
      "id on chunk_remote, a CONTENT HASH on share/s3 — two value spaces, and neither keys a row " \
      "in this database. This map once drew it into `versions`, a recorded mistake (CLAUDE.md §5)",
    "file_attachments.version_id" =>
      "the same content token as previews.version_id, and the same recorded mistake " \
      "(CLAUDE.md §5)"
  }.freeze

  class << self
    def root = defined?(Rails) ? Rails.root : Pathname.new(File.expand_path("..", __dir__))
    def output_path   = root.join(OUTPUT)
    def template_path = root.join(TEMPLATE)

    # ---- the derived half ------------------------------------------------------
    #
    # Reads the dumps, not the live database: `bin/rails schema:map` needs no database, no LIBRARY_*
    # env and no network, and the map describes what is checked in.
    def tables
      @tables ||= SOURCES.flat_map { |db, path| parse(db, root.join(path).read) }
    end

    # [table, column] pairs the database itself enforces.
    def foreign_keys
      @foreign_keys ||= SOURCES.flat_map { |_db, path|
        root.join(path).read.lines.filter_map do |line|
          m = line.match(/^\s*add_foreign_key\s+"([^"]+)",\s*"([^"]+)"(.*)$/)
          next unless m
          [ m[1], m[3][/column:\s*"([^"]+)"/, 1] || "#{m[2].sub(/s$/, '')}_id" ]
        end
      }.freeze
    end

    # EDGES plus one derived ownership edge per table carrying `user_id`: they are all the same edge,
    # and a new user-scoped table should get its arrow without anyone remembering. `fk` records
    # whether the database enforces that one (most do not: SQLite rebuilds a whole table to add one).
    def edges
      @edges ||= begin
        authored = EDGES.map { |f, t, k, l| { "f" => f, "t" => t, "k" => k, "l" => l } }
        owned = tables.filter_map do |t|
          next if t["name"] == "users"
          next unless t["columns"].any? { |c| c["n"] == "user_id" }
          { "f" => "#{t['name']}.user_id", "t" => "users.id", "k" => "tenant", "l" => "owns",
            "fk" => foreign_keys.include?([ t["name"], "user_id" ]) }
        end
        (authored + owned).freeze
      end
    end

    # ---- the guard -------------------------------------------------------------
    # Empty means the authored half still agrees with the schema. Anything else is a sentence a
    # person has to act on, so each names the table and the fix.
    def problems
      found = tables.to_h { |t| [ t["name"], t ] }
      out = []

      placed = LAYOUT.flat_map { |c| c["tables"] }
      (found.keys - placed).each do |name|
        out << "#{name} is not in SchemaMap::LAYOUT — decide which column it belongs in"
      end
      (placed - found.keys).each do |name|
        out << "SchemaMap::LAYOUT places #{name}, which no schema dump defines"
      end

      EDGES.each do |from, to, kind, _label|
        [ from, to ].each do |ref|
          table, column = ref.split(".", 2)
          t = found[table]
          next out << "edge #{from} -> #{to} names table #{table}, which does not exist" unless t
          next if column == "id"
          unless t["columns"].any? { |c| c["n"] == column }
            out << "edge #{from} -> #{to} names #{ref}, which does not exist"
          end
        end

        enforced = foreign_keys.include?(from.split(".", 2))
        if kind == "fk" && !enforced
          out << "#{from} is drawn as a database foreign key, but no add_foreign_key declares it"
        elsif kind == "app" && enforced
          out << "#{from} is drawn as app-level, but the database enforces it — mark it \"fk\""
        end
      end

      foreign_keys.each do |table, column|
        next if column == "user_id" # carried by the derived ownership edges
        next if EDGES.any? { |from, _t, _k, _l| from == "#{table}.#{column}" }
        out << "#{table}.#{column} is a foreign key no edge draws — add it to SchemaMap::EDGES"
      end

      out.concat(classification_problems(tables))
    end

    # The completeness rule. Every column `reference_shaped_columns` names is drawn (the source of a
    # line in EDGES) or listed in NOT_EDGES, exactly one. Inputs are arguments so the suite can plant
    # each failure on synthetic tables; `problems` runs it on the real dumps.
    def classification_problems(tables, edges: EDGES, not_edges: NOT_EDGES)
      asked = reference_shaped_columns(tables)
      drawn = edges.map(&:first).to_set
      out = asked.filter_map do |ref|
        listed = not_edges.key?(ref)
        next if drawn.include?(ref) != listed # exactly one of the two: classified

        if listed
          "#{ref} is both drawn in SchemaMap::EDGES and listed in SchemaMap::NOT_EDGES — it is one or the other"
        else
          "#{ref} looks like a reference and nothing classifies it — draw it in SchemaMap::EDGES, " \
          "or list it in SchemaMap::NOT_EDGES with the reason it is not a join"
        end
      end
      (not_edges.keys - asked).each do |ref|
        out << "SchemaMap::NOT_EDGES lists #{ref}, which is not a *_id column the rule asks about " \
               "(the primary schema's, user_id aside) — remove it"
      end
      out
    end

    # What the rule asks about, as "table.column": every `*_id` column of the primary schema except
    # `user_id`, which `edges` draws by construction. The other three dumps are Solid
    # Queue/Cache/Cable's own schema, where this app decides no join.
    def reference_shaped_columns(tables)
      tables.select { |t| t["db"] == "primary" }.flat_map do |t|
        t["columns"].filter_map do |c|
          "#{t['name']}.#{c['n']}" if c["n"].end_with?("_id") && c["n"] != "user_id"
        end
      end
    end

    # ---- assembly + render -----------------------------------------------------
    def data
      by_name = tables.to_h { |t| [ t["name"], t ] }
      sources = edges.map { |e| e["f"] }.to_set
      targets = edges.map { |e| e["t"] }.to_set

      placed = LAYOUT.each_with_index.flat_map do |col, ci|
        col["tables"].each_with_index.map do |name, oi|
          t = by_name.fetch(name)
          columns = [ { "n" => "id", "t" => "bigint", "req" => true, "pk" => true } ] + t["columns"]
          columns = columns.map { |c| annotate(c, t, name, sources, targets) }
          { "name" => name, "db" => t["db"], "group" => col["group"],
            "col" => ci, "order" => oi, "columns" => columns }
        end
      end

      { "columns" => LAYOUT.map { |c| c.slice("label", "group", "sub") },
        "tables" => placed, "edges" => edges }
    end

    # The JSON the page carries. Public because the suite asks whether a stale page is stale because
    # the schema moved or because the template did.
    def payload
      json = JSON.generate(data, ascii_only: true, script_safe: true)
      raise "the data carries a </script> sequence" if json.include?("</script")
      json
    end

    def render
      html = template_path.read.sub("__DATA__") { payload }
      raise "the template kept its __DATA__ placeholder" if html.include?("__DATA__")
      # The page is written pure ASCII on purpose: it is opened straight off disk as often as it
      # is served, and a file:// load with no charset declared decodes as the platform default,
      # which turns every glyph in the legend into mojibake.
      raise "non-ASCII leaked into the page" if html.bytes.any? { |b| b > 127 }
      html
    end

    def write!
      output_path.write(render)
      output_path
    end

    def current? = output_path.exist? && output_path.read == render

    private

    # Per-column badges the page draws. `key` marks a column something points at that is not a
    # primary key (`nodes.node_id` above all).
    #
    # It returns a copy and must keep doing so: `tables` is memoized, and badging in place would
    # change what `SchemaMap.tables` means depending on what had already run in the process. Absent
    # badges are omitted, never nil, and the six are appended in u/ix/ref/fkc/key/cu order:
    # `JSON.generate` keeps insertion order and the checked-in page is compared byte for byte.
    def annotate(col, table, name, sources, targets)
      ref = "#{name}.#{col['n']}"
      single = table["indexes"].find { |i| i["cols"] == [ col["n"] ] }
      badges = {}
      badges["u"]   = true if single && single["unique"]
      badges["ix"]  = true if table["indexes"].any? { |i| i["cols"].first == col["n"] } && !col["pk"]
      badges["ref"] = true if sources.include?(ref)
      badges["fkc"] = true if foreign_keys.include?([ name, col["n"] ])
      badges["key"] = true if targets.include?(ref) && !col["pk"]
      composite = table["indexes"].find { |i| i["unique"] && i["cols"].size > 1 && i["cols"].include?(col["n"]) }
      badges["cu"] = composite["cols"].join(", ") if composite
      col.merge(badges)
    end

    # A schema dump is generated Ruby with a shape that has been stable for years, so it is read
    # line by line rather than evaluated: `load`ing it would need a database connection and would
    # run migrations' worth of code to answer a question about text.
    def parse(db, source)
      out = []
      current = nil
      source.each_line do |line|
        if (m = line.match(/^\s*create_table\s+"([^"]+)"/))
          current = { "name" => m[1], "db" => db, "columns" => [], "indexes" => [] }
          out << current
        elsif current.nil?
          next
        elsif line.match?(/^  end$/) # closes the create_table block; nothing else sits at 2 spaces
          current = nil
        elsif (m = line.match(/^\s*t\.(\w+)\s+"([^"]+)"(.*)$/))
          current["columns"] << column(m[1], m[2], m[3])
        elsif (m = line.match(/^\s*t\.index\s+\[\s*("[^\]]*?)\s*\](.*)$/))
          current["indexes"] << { "cols" => m[1].scan(/"([^"]+)"/).flatten,
                                  "unique" => m[2].include?("unique: true") }
        end
      end
      out
    end

    def column(type, name, opts)
      precision = opts[/precision:\s*(\d+)/, 1]
      scale     = opts[/scale:\s*(\d+)/, 1]
      limit     = opts[/limit:\s*(\d+)/, 1]
      rendered = type.dup
      rendered << "(#{precision},#{scale})" if precision && scale
      rendered << "(#{limit})" if limit && !precision
      col = { "n" => name, "t" => rendered }
      col["req"] = true if opts.include?("null: false")
      if (default = opts[/default:\s*("(?:[^"]*)"|\{\}|\[\]|[-\w.]+)/, 1])
        col["d"] = default.delete('"')
      end
      col
    end
  end
end
