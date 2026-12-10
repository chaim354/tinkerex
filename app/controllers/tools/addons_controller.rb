module Tools
  # The generic addon surface. Nothing here knows about any particular addon, which is why shipping
  # a new addon needs no Rails redeploy.
  class AddonsController < BaseController
    include Tools::LibraryFolders
    include AddonDoor

    # The defaults keep every published bundle's behaviour. Both are per request: at most this many
    # files in one save, and at most this many bytes across all of them. `ADDON_SAVE_MAX_BYTES` is
    # deliberately not a per-file cap; making it one would loosen the rule eightfold.
    DEFAULT_MAX_FILES = 8
    # 4 MB, chosen against Rack. The two wire shapes hit different Rack limits:
    #
    #   url-encoded POST -> Rack::QueryParser::BYTESIZE_LIMIT, 4 MiB (env
    #                       RACK_QUERY_PARSER_BYTESIZE_LIMIT). A larger body is a 400 while params
    #                       are parsed, before this action runs, so raising ADDON_SAVE_MAX_BYTES past
    #                       ~4 MiB buys nothing for this shape.
    #   multipart POST   -> RACK_MULTIPART_PARSER_BYTESIZE_LIMIT, default 10 GiB. The query
    #                       parser's limit never applies, including to the JSON `files` field
    #                       inside a multipart body.
    #
    # So raising the cap works for the SDK (always multipart) and not for a hand-rolled url-encoded
    # POST, which fails loudly with a 400.
    DEFAULT_MAX_BYTES = 4_000_000

    # Read per request, not frozen at boot, so tests can move the limit. A garbage value falls back to
    # the default, never to 0: `"four".to_i` is 0, and an operator typo must not turn the save door
    # off, or the cap off.
    def self.max_files = positive_env_int("ADDON_SAVE_MAX_FILES", DEFAULT_MAX_FILES)
    def self.max_bytes = positive_env_int("ADDON_SAVE_MAX_BYTES", DEFAULT_MAX_BYTES)

    def self.positive_env_int(name, fallback)
      value = Integer(ENV[name].to_s, exception: false)
      value&.positive? ? value : fallback
    end

    def show
      @importmap = merged_importmap
      @default_parent_node_id = tool_destination_node_id
      # Both shapes of "where does this save go?", because a bundle may be built against either: the
      # flat `folders` list for a <select>, and the one path a chooser trigger shows. Rails cannot
      # know which a published bundle reads (§14c).
      @folders = folder_options
      @default_folder_label = folder_path_label(@default_parent_node_id)
      # The top bar's Upload starts where this tool's save starts, so the two agree on the page.
      # `path_for` answers "" for the root and nil for a broken chain; both read as the root caption.
      use_folder_destination(@default_parent_node_id, path: library_tree.path_for(@default_parent_node_id))
      @service_url = service_base_url
      @ctx = addon_ctx
    end

    # The one save door for every addon. Generation happens in the browser, so the bytes arrive in
    # the request, bounded here because a client-supplied body is not a trusted size.
    #
    # The state and its files are one unit of work: no AddonState/AddonFile row may claim a save that
    # did not complete, and a collision is a routine 422, not a 500. The transaction does not cover
    # bytes already written on share/s3: they become ordinary library files. That is deliberately
    # not "fixed" with a compensating delete, which is §14a's copy->delete->tombstone landmine.
    def create
      files = parse_files
      return head(:unprocessable_entity) if files.nil?

      # The target of a revision, or nil for a new box, resolved before any write.
      #
      # An id that does not resolve is a 404, not a fallback to creating: creating would file a
      # revision of an existing design as an unrelated one.
      #
      # `present?`, not `!nil?`: a bundle's empty hidden `state_id` field means "no target yet" and
      # must create (§14c). The `!nil?` spelling turns every such save into a 404.
      state = nil
      if params[:state_id].present?
        state = find_addon_state(params[:state_id])
        return render_no_such_state if state.nil?
      end

      parent_node_id = chosen_parent_node_id
      # What this revision may overwrite; `{}` for a new box, so a save with no `state_id` is unchanged.
      owned = owned_destinations(state)
      # Two collision checks against two different folders, not redundancy: #refuse_taken_names! asks
      # about the picked folder and is terminal; #resolve_placements asks about the category folder
      # the sweep will file into and is answerable. Each method states its own half.
      refuse_taken_names!(files, parent_node_id, owned)
      placements = resolve_placements(files, parent_node_id, owned)
      return if render_would_replace(files, placements)

      # Here, just before the transaction and shared by both branches: `require` raises
      # ParameterMissing (400), and any earlier would answer 400 where a nameless save with a taken
      # filename answers 422.
      name = params.require(:name)
      data = parse_data

      addon_files = nil
      ApplicationRecord.transaction do
        if state
          # A revision renames the box when the name changed: `name` belongs to the design, not one
          # snapshot.
          #
          # The increment is an unlocked read-modify-write, on purpose. A double-click computes N+1
          # twice; the snapshot table's unique index on [addon_state_id, revision] turns the loser
          # into a RecordNotUnique 500 that rolls back before any write, and a retry succeeds. A
          # `state.lock!` would add a lock-ordering edge inside a transaction that can go on to
          # lock the users row (§14e's deadlock rule), which is not worth it for this race.
          state.update!(name:, data:, revision: state.revision + 1)
        else
          # Through #addon_states, the one place a scope divergence would file rows under the wrong key.
          state = addon_states.create!(name:, data:)
        end
        # The create branch takes this line too, so a history is complete from its first save
        # (revision 1). A history starting at 2 could not restore the original.
        state.revisions.create!(revision: state.revision, data: state.data)
        addon_files = Addons::LibraryOutput.write(
          user: current_user, state:, parent_node_id:,
          files: files.each_with_index.map do |f, i|
            # An allowlist of the placement keys LibraryOutput reads, not a skip-list (§14b): an
            # unread key would be silently ignored downstream. `:folder` and `:owned` belong to the
            # 409 decision and mean nothing to a write. `{}.slice` is `{}`, so LibraryOutput's
            # absent-vs-nil distinction for `:parent_node_id` survives.
            { name: f.name, bytes: f.bytes, content_type: f.content_type, role: "output" }
              .merge(placements[i].slice(:parent_node_id, :replace))
          end
        )
      end
      record_source_links(state, addon_files)

      # The eager intake nudge (§14f): without it an output saved at a project root waits for the
      # next sweep or scan. The sweep is also how a save reaches a project; this door attaches nothing
      # itself. One sweep per save: every file shares `parent_node_id` and the sweep covers the
      # owning project. After record_source_links, so a link write that raises does so before the
      # sweep has moved anything.
      intake_result = intake_project_folder(addon_files.first&.node_id)

      # `@addon.key`, not `states_key`: this builds a route back to this addon's page, not a data scope.
      redirect_to tools_addon_path(@addon.key),
                  notice: project_intake_sentence("Saved “#{state.name}”", intake_result,
                                                  unfiled_by_conflict(intake_result, files.map(&:name)))
    end

    private

    # Where a save starts. The bundle shows this folder in its own "Save into" field and the user
    # changes it there; this decides only where the field begins. First answer wins:
    #
    #   1. `?in=` naming a live folder of this user's (New ▸ <tool> from a folder).
    #   2. `?file=` naming a live file of this user's ("Open in <tool>"): that file's folder, mapped
    #      up to its owning project's folder for step 4's reason.
    #   3. `?state=` naming one of this tool's saved states: the folder its latest output is in now,
    #      so a revision starts where its file is and #resolve_placements' owned arm replaces it there.
    #   4. The folder of this tool's most recent live output, mapped up to its owning project's
    #      folder. Intake files outputs into category folders, where a same-name save is a terminal
    #      422; at the project root it reaches the 409 "save as revision" offer.
    #   5. nil, the library root.
    #
    # Never session or user state (architecture_invariants_test.rb forbids a current project).
    def tool_destination_node_id
      return @tool_destination_node_id if defined?(@tool_destination_node_id)

      @tool_destination_node_id = destination_from_param || destination_from_file_or_outputs
    end

    # Step 1. A String only: `?in[]=a&in[]=b` is an Array, and `find_by(node_id: [...])` answers
    # whichever row the planner meets first.
    def destination_from_param
      id = params[:in]
      return nil unless id.is_a?(String) && id.present?

      current_user.nodes.present.find_by(node_id: id, kind: "dir")&.node_id
    end

    # Steps 2–5. Step 2 lives here, not as another `||` operand, because nil (the root) is one of its
    # answers: a file at the root starts its tool at the root rather than falling through.
    #
    # The file's folder must be a live dir. A live file under a tombstoned folder is reachable on
    # share and s3 before the next scan; `owning_project_folder` answers nil for that broken chain,
    # and `|| parent` would start the tool inside the tombstone. A gone folder falls through instead.
    def destination_from_file_or_outputs
      if (file = launch_file)
        parent = file.parent_node_id
        return nil if parent.nil?
        return owning_project_folder(parent) || parent if library_tree.dir?(parent)
      end

      destination_from_outputs
    end

    # Steps 3–5. `empty?`, never `any?`: `[nil]` means "its output is at the library root", and
    # `[nil].any?` is false, which would fall through to another box's folder.
    def destination_from_outputs
      if (state = find_addon_state(params[:state]))
        rows = latest_output_folder(addon_states.where(id: state.id))
        return rows.first unless rows.empty?
      end

      rows = latest_output_folder(addon_states)
      return nil if rows.empty? || rows.first.nil?

      owning_project_folder(rows.first) || rows.first
    end

    # `[]` when no live output exists, `[nil]` when the newest sits at the root, `[id]` otherwise.
    # `pluck` + `limit(1)`, not `pick`, which answers nil for both "no row" and "the root".
    #
    # One statement. The folder is a LEFT join so an output at the root is still a row, and a dead
    # folder disqualifies its output rather than answering a tombstone's id. States order by
    # `updated_at` (every save touches the state); within a state, `addon_files.revision DESC`
    # prefers its latest save's output. A file row's `updated_at` cannot stand in: one save writes
    # its rows in sequence, so newest-first would reverse that save's own order.
    def latest_output_folder(states)
      states
        .joins("INNER JOIN addon_files ON addon_files.addon_state_id = addon_states.id")
        .joins("INNER JOIN nodes outputs ON outputs.user_id = addon_states.user_id " \
               "AND outputs.node_id = addon_files.node_id")
        .joins("LEFT JOIN nodes folders ON folders.user_id = outputs.user_id " \
               "AND folders.node_id = outputs.parent_node_id")
        .where("outputs.deleted = ? AND outputs.kind = ?", false, "file")
        .where("outputs.parent_node_id IS NULL OR (folders.deleted = ? AND folders.kind = ?)", false, "dir")
        .order(Arel.sql("addon_states.updated_at DESC, addon_states.id DESC, " \
                        "addon_files.revision DESC, addon_files.position ASC, addon_files.id ASC"))
        .limit(1)
        .pluck(Arel.sql("outputs.parent_node_id"))
    end

    # The nearest folder at or above `folder_id` that a project claims, or nil. Walks the request's
    # Library::Tree, so it costs one pluck and no query per level.
    def owning_project_folder(folder_id)
      chain = library_tree.ancestors_of(folder_id)
      return nil if chain.nil?

      claimed = current_user.projects.where.not(folder_node_id: nil).pluck(:folder_node_id).to_set
      chain.compact.find { |id| claimed.include?(id) }
    end

    # The `?state=` deep link, validated: the id of the saved item this page was opened for, or nil.
    # Unknown, foreign, another addon's or malformed all answer nil and the page renders normally: a
    # stale bookmark must never 404 the tool. Here the id is a hint, where #create and
    # AddonStateRevisionsController treat it as a target and 404 (AddonDoor#find_addon_state).
    #
    # No `blank?` short-circuit: `find_by(id: "")` returns nil on every adapter, so it would guard
    # nothing. The save door's `present?` is the opposite case and stays.
    def launch_state_id = find_addon_state(params[:state])&.id

    # The `?file=` hint: the live file of this user's the tool was opened on, or nil. A hint exactly
    # as `?state=` and `?in=` are: a folder, a tombstone, a stranger's file or an unknown id answers
    # nil and the page renders, so a link that outlived its file never takes the tool down.
    #
    # A String only: an Array is an IN lookup that resolves to a file nobody named, which the bundle
    # would then read and name its output after. `kind: "file"` because a directory has no bytes;
    # `present` because a tombstone's bytes are in the trash.
    #
    # Memoised on `defined?`, not `||=`, because nil is the ordinary answer and two methods ask.
    def launch_file
      return @launch_file if defined?(@launch_file)

      @launch_file = find_launch_file(params[:file])
    end

    def find_launch_file(raw)
      return nil unless raw.is_a?(String) && raw.present?

      current_user.nodes.present.find_by(node_id: raw, kind: "file")
    end

    # The SDK's view of the host, as one serialized value of what the server knows. addon_controller.js
    # adds the browser-side members (`chooseFolder`, a function, and the CSRF token from its meta
    # tag), which keeps this JSON-serializable and the token in one place.
    #
    # The nine legacy data attributes stay; this is an addition (docs/addon-api-v1.md §6).
    def addon_ctx
      {
        apiVersion: Addons::Registry::API_VERSION,
        hostLevel: Addons::Host::LEVEL,
        capabilities: Addons::Host.capabilities,
        addon: { key: @addon.key },
        urls: {
          save: tools_addon_path(@addon.key),
          states: tools_addon_states_path(@addon.key),
          # A base ending in "/"; a bundle appends `${service}/${path}`.
          service: @service_url,
          # Also a base: append one node id. Emitted for every addon, declared `library:read` or not:
          # the endpoint's own check is the gate, and withholding the URL would turn a missing
          # declaration into a broken SDK method instead of the 403 that names it.
          file: file_base_url,
          children: library_children_path,
          create: library_folders_path
        },
        defaultFolder: { nodeId: @default_parent_node_id, label: @default_folder_label },
        # What this page was opened for, resolved server-side so ownership is checked before an id
        # reaches a bundle. Always present with real nulls, never missing keys: `undefined` cannot be
        # told apart from an older host. A small object so later keys are additive.
        #
        # The SDK's `host.launch` getter defaults all three to null for a host that sends no `launch`,
        # so dropping one of them here would not surface as an error. Keep all three.
        #
        # `fileName` travels because `host.files.read` answers bytes with no name, and a bundle needs
        # it to tell `.stl` from `.obj` and to name what it writes back.
        launch: { stateId: launch_state_id, fileId: launch_file&.node_id, fileName: launch_file&.name }
      }
    end

    # The base a bundle appends `service_name/path` to. Derived from the real route by placeholder
    # substitution, never a literal, so a change to the route's shape cannot desync it.
    # `delete_suffix` matches literally, so an addon key equal to a placeholder is still correct.
    def service_base_url
      tools_addon_service_path(@addon.key, "__SERVICE__", "__PATH__").delete_suffix("__SERVICE__/__PATH__")
    end

    # The base a bundle appends one node id to; derived the same way, for the same reason.
    def file_base_url
      tools_addon_file_path(@addon.key, "__NODE__").delete_suffix("__NODE__")
    end

    # The (parent, name) pairs the target state already owns: what a revision may overwrite, and
    # nothing else. `{}` for a new box, which keeps every save with no `state_id` unchanged (§14c).
    # Keyed by (parent, name) because that is what both collision checks ask, in one query per save.
    #
    # A stale row still counts: a state keeps the AddonFile row of an output a later revision stopped
    # emitting (a save door must not delete user bytes), so re-emitting that name replaces the file
    # this same box produced.
    #
    # `.present` so a tombstone is not a collision, matching #refuse_taken_names!'s scope. The
    # `current_user` scope is defence in depth for node ids that came from another table.
    def owned_destinations(state)
      return {} if state.nil?

      node_ids = state.files.pluck(:node_id)
      return {} if node_ids.empty?

      current_user.nodes.present.where(node_id: node_ids)
                  .pluck(:parent_node_id, :name, :node_id)
                  .to_h { |parent, name, node_id| [ [ parent, name ], node_id ] }
    end

    # The lineage of a generated file: which of the maker's own files it was generated from.
    #
    # One documented convention: `data` is opaque JSON, and the openscad bundle writes the node id of
    # the source .scad as `data["node_id"]`. Other bundles write no such key, and a bundled
    # generator is a catalog key, not a file, so it writes no link. This reads one key and refuses
    # nothing (§14c).
    #
    # The value is resolved, never trusted: a link is written only when it names a live file this
    # user owns, so a bundle that spells it differently writes no links rather than wrong ones. The
    # link is written unasked; the `×` on the output's page withdraws it.
    def record_source_links(state, addon_files)
      source_id = state.data.is_a?(Hash) ? state.data["node_id"].to_s : ""
      return if source_id.blank?
      return unless current_user.nodes.present.exists?(node_id: source_id, kind: "file")

      addon_files.each do |f|
        next if f.node_id == source_id

        current_user.file_links.create!(from_node_id: f.node_id, to_node_id: source_id,
                                              kind: "derived_from")
      rescue ActiveRecord::RecordNotUnique
        # A revision rewrites the same node, so every second save of a design meets its own link.
        # FileLink has only the unique index, so without this arm that save is a 500 after its bytes
        # landed. Rescued per file so one collision does not skip the outputs after it.
      end
    end

    # All the names, checked before any byte is written:
    #
    # 1. Chunk_remote has no clobber check of its own. Share and s3 refuse a taken destination in
    #    FileLayer#write; without this, chunk would create two siblings with one name, illegal the
    #    moment a device materializes the directory. One condition, one answer across backends.
    # 2. LibraryOutput writes one file at a time, so a collision on file #3 has already written #1
    #    and #2, which on share/s3 a rollback cannot take back. Asking first fails before any write.
    #
    # A check, not a lock (as S3#write's head-then-put, §14a): two simultaneous saves can both pass.
    # Closing that would need server-side adjudication of sibling names, which the sync model rules
    # out: the client adjudicates collisions, and a unique (user, parent, name) index would break it.
    #
    # Raises UnsupportedOperation so it lands on AddonDoor's one mapping: "the destination is taken"
    # is UnsupportedOperation (§14a), and a second spelling is the drift that rule forbids.
    #
    # An owned destination is exempt, and only an owned one: naming the state is the consent to
    # rewrite its own file, and no overwrite makes somebody else's file right to rewrite. The
    # exemption excludes one node (`except_node_id:`); it does not skip the question. On chunk_remote
    # two live siblings can share a (parent, name), and skipping the query would rewrite and adopt
    # the one this state does not own. Excluding only the owned node leaves the stranger's in the
    # result, so the answer is a 422.
    #
    # This also makes arm 2 of #resolve_placements safe with its cheaper `.key?`: once this passes,
    # only the owned node holds that (parent, name). Keep this check before that one.
    #
    # `owned` is required, not defaulted, on both methods: the halves fail in opposite directions if
    # one is dropped (a wrong refusal here; a create that duplicates a name on chunk there), and
    # #resolve_placements must mark the same file `replace: true` or the write lands as a create.
    def refuse_taken_names!(files, parent_node_id, owned)
      taken = files.map(&:name).select do |name|
        current_user.library_name_taken?(parent_node_id:, name:,
                                         except_node_id: owned[[ parent_node_id, name ]])
      end
      return if taken.empty?

      raise FileLayer::UnsupportedOperation,
            "#{taken.map(&:inspect).join(', ')} already #{taken.one? ? 'exists' : 'exist'} in that " \
            "folder. Rename the save or pick another folder."
    end

    # Per file: where it goes and whether it replaces what is there. An empty hash is "the picked
    # folder, create". Per file, not per save, because one save can collide on some outputs and not
    # others (boxes emits `<base>.svg` and `<base>-plan.svg` together).
    #
    # Two ways to land on a replace:
    #
    #   1. The category folder the sweep would file into is occupied. The destination is the
    #      occupant's own parent, which exists; nothing here mkdirs.
    #   2. The picked folder already holds this state's own output. Intake's destination is nil for
    #      anything but a project folder's root, so the ordinary re-save of a box in a plain folder
    #      never reaches arm 1. Without this arm it lands as a create: a duplicate name on chunk, and
    #      on share/s3 the port's clobber refusal undoes the exemption. `folder:` is absent because
    #      an owned placement never reaches the 409 body.
    #
    # Arm 1 wins when both apply (own output in the picked folder, a stranger's file of the same name
    # in the category folder): a 409 naming the category folder and no write, rather than a silent
    # replace of either file. Do not reorder.
    #
    # `owned` marks a collision the caller consented to by naming this state. It still sets
    # `replace: true`, and keeps #render_would_replace from asking again.
    def resolve_placements(files, parent_node_id, owned)
      files.map do |f|
        dest = current_user.filing_destination_for(parent_node_id:, name: f.name)
        occupied = dest&.occupied_by
        if occupied
          { folder: dest.folder, parent_node_id: occupied.parent_node_id, replace: true,
            owned: owned[[ occupied.parent_node_id, occupied.name ]] == occupied.node_id }
        elsif owned.key?([ parent_node_id, f.name ])
          { parent_node_id:, replace: true, owned: true }
        else
          {}
        end
      end
    end

    # 409 when a save would replace something and the user has not said so. Answers true if it
    # rendered, so #create can return.
    #
    # 409, not #refuse_taken_names!'s 422: 422 means "that name is taken where you asked" and never
    # succeeds on retry; 409 means "resend with overwrite and it will". One is an error, the other a
    # question. The body names every colliding file and its folder so the dialog can say which.
    #
    # Older bundles branch on `res.ok` alone and read a 409 as "Save failed.", which is honest. An
    # owned placement is never asked about: naming the state is the consent.
    def render_would_replace(files, placements)
      return false if params[:overwrite].present?

      colliding = files.zip(placements).select { |_f, p| p[:replace] && !p[:owned] }
      return false if colliding.empty?

      render json: { error: "would_replace",
                     files: colliding.map { |f, p| { name: f.name, folder: p[:folder] } } },
             status: :conflict
      true
    end

    # One save file, normalized out of either wire shape, so everything downstream sees one shape.
    SaveFile = Data.define(:name, :content_type, :bytes)

    # Returns nil (422) rather than raising, so a malformed or oversized payload is a routine refusal.
    #
    # Two wire shapes, one ordered list, and the JSON array is always the list:
    #
    #   {name, content_type, body}  the original shape, a String inside the JSON field. Every
    #                               published bundle sends it and it must keep working (§14c).
    #   {name, part: "f0"}          the bytes are a real multipart file part, `parts[f0]`. This is
    #                               what makes binary output possible.
    #
    # The JSON array stays the manifest because order matters (AddonFile#position, and
    # `placements[i]`), and two collections have no ordering rule.
    #
    # The name always comes from the JSON entry, never the part's filename: one source, so the name
    # checks cover both shapes. The content type is the opposite: for a part it comes from the part,
    # never guessed from the name.
    #
    # A text file's content must never travel as a bare multipart text field: multipart encoding
    # normalizes text entries' newlines to CRLF (§14c). A `body` inside JSON is escaped, and a
    # `parts[…]` entry is a file part sent verbatim, so both shapes are safe. Do not add a third.
    def parse_files
      parsed = JSON.parse(params[:files].to_s)
      return nil unless parsed.is_a?(Array) && parsed.any? && parsed.size <= self.class.max_files

      # Two phases: sources are sized before any is read, so a save over the cap is refused without
      # its bytes entering the Rails heap.
      sources = parsed.map { |f| file_source(f) }
      return nil if sources.any?(&:nil?)
      # Both halves of the leaf-name door check (§14b), before any write. On chunk_remote nothing
      # downstream validates the name, so this is the guard against a live "../../escape.txt".
      return nil unless parsed.all? { |f| Node.valid_leaf_name?(f["name"]) }
      # The library's reserved namespace (.DS_Store, .trash, .maker-tmp-*). The door enforces the
      # union of the adapters' guards (Library::ReservedNames).
      return nil unless parsed.none? { |f| Library::ReservedNames.reserved?(f["name"]) }
      # Within one save too: the database cannot see two files in this batch claiming one name.
      return nil unless parsed.map { |f| f["name"] }.uniq.size == parsed.size
      # Sized, not read: an UploadedFile's size is the tempfile's stat.
      return nil if sources.sum(&:size) > self.class.max_bytes

      parsed.each_with_index.map do |f, i|
        SaveFile.new(name: f["name"], content_type: sources[i].content_type, bytes: sources[i].bytes)
      end
    rescue JSON::ParserError
      nil
    end

    # One file's bytes and declared type, resolved but not yet read; nil means refuse. `bytes` is
    # called only after every check has passed, once per file.
    FileSource = Data.define(:content_type, :size, :reader) do
      def bytes = reader.call
    end

    def file_source(entry)
      return nil unless entry.is_a?(Hash)
      return inline_file_source(entry) if entry["part"].nil?

      part = uploaded_part(entry["part"])
      return nil if part.nil?

      # From the part, never guessed; a blank type is octet-stream. The JSON entry's `content_type`
      # is ignored for a part entry: one value, one source. The SDK stamps the author's type onto the
      # part, so the author's choice still lands here.
      FileSource.new(content_type: part.content_type.presence || "application/octet-stream",
                     size: part.size, reader: -> { part.read })
    end

    def inline_file_source(entry)
      body = entry["body"]
      return nil unless body.is_a?(String)

      FileSource.new(content_type: entry["content_type"], size: body.bytesize, reader: -> { body })
    end

    # The part a JSON entry names, or nil. Two guards on a client-supplied key indexing params:
    #
    #   1. Looked up inside `parts[…]`, never the top level of `params`, where `part: "name"` would
    #      resolve to the state's name and `part: "files"` to this JSON blob.
    #   2. The value must be an UploadedFile. A plain `parts[f0]=hello` String has a character
    #      `#size` (mis-measuring the cap) and no `#read`, which would be a 500.
    def uploaded_part(key)
      return nil unless key.is_a?(String) && key.present?

      parts = params[:parts]
      return nil unless parts.is_a?(ActionController::Parameters)

      part = parts[key]
      part.is_a?(ActionDispatch::Http::UploadedFile) ? part : nil
    end

    def parse_data
      parsed = JSON.parse(params[:data].to_s)
      parsed.is_a?(Hash) ? parsed : {}
    rescue JSON::ParserError
      {}
    end

    # The host's pins plus the addon's as one map: a document may have only one importmap. Built per
    # request from config.importmap.paths, never by mutating the process-global
    # Rails.application.importmap, which must not acquire addon entries.
    def merged_importmap
      map = Importmap::Map.new
      Rails.application.config.importmap.paths.each { |path| map.draw(path) }
      @addon.pins.each { |name, asset| map.pin name, to: tools_addon_asset_path(@addon.key, asset) }
      map
    end
  end
end
