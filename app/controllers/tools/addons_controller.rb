module Tools
  # THE generic addon surface. Nothing here knows about any particular addon — that is precisely why
  # shipping a new addon needs no Rails redeploy (spec §3.1).
  class AddonsController < BaseController
    include Tools::LibraryFolders
    include AddonDoor

    # TODAY'S NUMBERS, KEPT AS THE DEFAULTS SO NO PUBLISHED BUNDLE CHANGES BEHAVIOUR (spec §10.3).
    # Both are per-REQUEST: at most this many files in one save, and at most this many bytes ACROSS
    # ALL OF THEM. `ADDON_SAVE_MAX_BYTES` is deliberately NOT a per-file cap — making it one would
    # LOOSEN today's rule (8 files × 4 MB = 32 MB where 4 MB is refused now), and a cap that grows
    # when it is made explicit is not the same cap.
    DEFAULT_MAX_FILES = 8
    # 4 MB, and the number is chosen against Rack rather than picked. THE TWO WIRE SHAPES HIT
    # DIFFERENT RACK LIMITS, WHICH IS THE WHOLE REASON THIS COMMENT SURVIVES THE CAP BECOMING
    # TUNABLE — verified against rack 3.2.6, not assumed:
    #
    #   url-encoded POST -> Rack::QueryParser::BYTESIZE_LIMIT, 4_194_304 (4 MiB), env
    #                       RACK_QUERY_PARSER_BYTESIZE_LIMIT. A body at or above it never reaches
    #                       this action: each_query_pair raises QueryLimitError ->
    #                       ActionController::BadRequest (400) while parsing params, before
    #                       load_addon or create runs. So for THIS shape, raising
    #                       ADDON_SAVE_MAX_BYTES past ~4 MiB buys nothing — the app-level 422 is
    #                       simply replaced by Rack's bare 400.
    #   multipart POST   -> a DIFFERENT limit entirely, Rack::Multipart::Parser's own
    #                       RACK_MULTIPART_PARSER_BYTESIZE_LIMIT, default 10 GiB. The query
    #                       parser's 4 MiB never applies, INCLUDING to the JSON `files` text field
    #                       inside a multipart body — multipart fields are parsed by the multipart
    #                       parser, not by each_query_pair.
    #
    # So an operator raising ADDON_SAVE_MAX_BYTES gets what they asked for from the SDK (which
    # always sends multipart) and not from a hand-rolled url-encoded POST. That asymmetry is Rack's,
    # not ours, and it fails LOUDLY (a 400) rather than silently.
    DEFAULT_MAX_BYTES = 4_000_000

    # READ PER REQUEST, NOT FROZEN AT BOOT, and that is for the tests as much as the operator: a
    # guard whose limit cannot be moved from a test is a guard that gets exercised with a 4 MB
    # payload or not at all. The cost is two ENV reads per save.
    #
    # A GARBAGE VALUE FALLS BACK TO THE DEFAULT RATHER THAN TO 0. `"four".to_i` is 0, and a 0 cap
    # refuses every save in the deployment — an operator typo must not be able to turn the save
    # door off, and must certainly not be able to turn the cap off either.
    def self.max_files = positive_env_int("ADDON_SAVE_MAX_FILES", DEFAULT_MAX_FILES)
    def self.max_bytes = positive_env_int("ADDON_SAVE_MAX_BYTES", DEFAULT_MAX_BYTES)

    def self.positive_env_int(name, fallback)
      value = Integer(ENV[name].to_s, exception: false)
      value&.positive? ? value : fallback
    end

    def show
      @importmap = merged_importmap
      @default_parent_node_id = tool_destination_node_id
      # BOTH shapes of "where does this save go?", because a bundle may be built against either.
      # `folders` is the flat [label, node_id] list the shipped bundles build a <select> from;
      # `default_folder_label` is the one path a chooser trigger shows. This repo cannot know which
      # a given bundle reads — publishing the bundle image is the addon deploy and Rails is never
      # rebuilt (§14c) — so it answers both until the addons repo says otherwise.
      @folders = folder_options
      @default_folder_label = folder_path_label(@default_parent_node_id)
      # The top bar's Upload starts where this tool's save starts, so the two agree on the page.
      # `path_for` answers "" for the root and nil for a broken chain; `.to_s` (inside
      # use_folder_destination) folds the second into the root caption.
      use_folder_destination(@default_parent_node_id, path: library_tree.path_for(@default_parent_node_id))
      @service_url = service_base_url
      @ctx = addon_ctx
    end

    # The ONE save door for every addon. Generation happens in the browser, so the bytes arrive in
    # the request — bounded here, because a client-supplied body is not a trusted size.
    #
    # THE STATE AND ITS FILES ARE ONE UNIT OF WORK. Before this transaction, a save whose second
    # file collided left the AddonState row committed with the AddonFile rows of however many
    # writes happened to land first — probed on share: four files with a collision at #2 and #3
    # produced two written files, an orphan state, and a 500. The state row is the addon's own
    # record of "this save happened"; committing it for a save that did not is worse than failing.
    #
    # WHAT THE TRANSACTION DOES NOT COVER, STATED PLAINLY SO NOBODY READS MORE INTO IT: on
    # share/s3 the bytes already written are FILES/OBJECTS in the user's library and a DB rollback
    # does not remove them. They become ordinary library files (the scan indexes them on its next
    # pass), which is the honest outcome — and deliberately not "fixed" by a compensating delete
    # here, because §14a's copy->delete->tombstone landmine is exactly what inventing one produces.
    # What the rollback buys is that no AddonState/AddonFile row claims a save that did not
    # complete, and that the caller gets a routine 422 naming the collision instead of a 500.
    def create
      files = parse_files
      return head(:unprocessable_entity) if files.nil?

      # THE TARGET OF A REVISION, or nil for a new box — resolved BEFORE any write, so an id this
      # door cannot honour costs nothing. #find_addon_state renders nothing and raises nothing, which
      # is what lets THIS caller answer 404 while the deep link answers a null and renders the page;
      # the `if` around it is what keeps its nil to one meaning here.
      #
      # 404 AND NOT A SILENT FALLBACK TO CREATING: an id that does not resolve is a bundle bug or a
      # stale tab, and creating a new box instead would file a revision of an existing design as an
      # unrelated one — the pile-up this whole feature exists to end, reintroduced by its own error
      # path.
      #
      # `present?` AND NOT `!params[:state_id].nil?`, WHICH IS THE TIDY-UP TO REFUSE. A bundle
      # rendering an EMPTY hidden `state_id` field is the natural way to say "no target yet", and
      # `""` must therefore CREATE — that is the §14c compatibility promise this whole method rests
      # on. The `!nil?` spelling turns every one of those saves into a 404, and left the entire
      # suite green until "an empty state_id creates, exactly as an absent one does" was written
      # for it.
      state = nil
      if params[:state_id].present?
        state = find_addon_state(params[:state_id])
        return render_no_such_state if state.nil?
      end

      parent_node_id = chosen_parent_node_id
      # WHAT THIS REVISION MAY OVERWRITE — `{}` for a new box, so a save sending no `state_id` hands
      # LibraryOutput a byte-identical argument to before.
      owned = owned_destinations(state)
      # TWO COLLISION CHECKS, AGAINST TWO DIFFERENT FOLDERS, AND THAT IS THE POINT rather than
      # redundancy: #refuse_taken_names! asks about the folder the user PICKED and is terminal,
      # #resolve_placements asks about the CATEGORY folder the sweep will file into and is
      # answerable. Both take `owned` because a revision meets whichever one its own file is
      # sitting in. Each method states its own half at length — deliberately not restated here,
      # since the argument moving in three places at once is how it drifts.
      refuse_taken_names!(files, parent_node_id, owned)
      placements = resolve_placements(files, parent_node_id, owned)
      return if render_would_replace(files, placements)

      # HOISTED OUT OF BOTH BRANCHES so they cannot drift on what a save's name and data are. Kept
      # HERE, immediately before the transaction rather than at the top of the action, because
      # `require` raises ParameterMissing (-> 400) and these used to be the transaction's first
      # statement: moving them any earlier would answer 400 where a nameless save with a taken
      # filename answers 422 today.
      name = params.require(:name)
      data = parse_data

      addon_files = nil
      ApplicationRecord.transaction do
        if state
          # A REVISION RENAMES THE BOX when the name changed — `name` is a property of the design,
          # not of one snapshot, so a rename has nowhere else to land. The snapshot below records
          # `data` only.
          #
          # THE INCREMENT IS A READ-MODIFY-WRITE AND IS DELIBERATELY NOT LOCKED. `state.revision`
          # was read before this transaction opened, so two concurrent revisions of the SAME item
          # by the SAME user — a double-click — both compute N+1. What the snapshot row's unique
          # index on [addon_state_id, revision] buys is that the loser gets a RecordNotUnique 500
          # instead of the two things that would otherwise both happen: a DUPLICATE REVISION NUMBER
          # (two rows at N+1 carrying different `data`, with nothing to say which is the real one)
          # and a LOST UPDATE on the state row itself. ACCEPTED: the transaction rolls back before
          # `LibraryOutput.write` runs, so nothing reaches the library, no snapshot is lost, and a
          # retry succeeds. A `state.lock!` here would buy that at the price of a NEW LOCK-ORDERING
          # EDGE inside a transaction that goes on to take `Sync::`'s own `FOR UPDATE` on the users
          # row via `next_seq!` (chunk mode) — precisely where §14e's deadlock rule lives, and a
          # deadlock this repo has already paid for once. Small race, right failure direction, not
          # worth a new lock next to that one.
          state.update!(name:, data:, revision: state.revision + 1)
        else
          # THROUGH #addon_states, WHICH IS THE ONE SITE WHERE A DIVERGENCE WOULD FILE ROWS UNDER
          # THE WRONG KEY — the read side merely fails to find them, this side creates them there.
          # `for_addon`'s `where(addon_key:)` populates the attribute through the relation, so this
          # is the same row the hand-built `create!(addon_key: @addon.states_key, …)` produced.
          state = addon_states.create!(name:, data:)
        end
        # THE CREATE BRANCH TAKES THIS LINE TOO, so a state's history is complete from its first
        # save — revision 1 is the schema default on `maker_addon_states.revision`, and the
        # migration's backfill wrote the same row for every state that predates this door. A
        # history that starts at 2 would make "restore the original" impossible for exactly the
        # designs a user has revised most.
        state.revisions.create!(revision: state.revision, data: state.data)
        addon_files = Maker::Addons::LibraryOutput.write(
          user: current_user, state:, parent_node_id:,
          files: files.each_with_index.map do |f, i|
            # AN ALLOWLIST OF THE TWO KEYS LibraryOutput ACTUALLY READS, not a skip-list of the
            # ones it does not — §14b's blind spot is this repo's recorded failure shape, and a
            # placement key this method does not read would be silently ignored downstream rather
            # than refused, with no test able to go red. TWO ARE DROPPED HERE TODAY, both for the
            # same reason: `:folder` is #render_would_replace's business (it names the folder in
            # the 409 body) and `:owned` is too (it suppresses that 409 for a revision landing on
            # its own file). Neither means anything to a WRITE. A non-colliding file's placement is
            # `{}`, and
            # `{}.slice` is `{}`, so `fetch(:parent_node_id, …)`'s absent-vs-nil distinction over
            # in LibraryOutput survives this untouched.
            { name: f.name, bytes: f.bytes, content_type: f.content_type, role: "output" }
              .merge(placements[i].slice(:parent_node_id, :replace))
          end
        )
      end
      record_source_links(state, addon_files)

      # THE EAGER NUDGE, and this door was the last browser-facing one without it. §14f names seven
      # ways a file reaches `Projects/<slug>/`; the three web upload doors call this inline and a
      # device push got one in 2b9ca85, but an addon save — where the user is watching the redirect
      # land, often in a project folder (#tool_destination_node_id starts a tool whose last output
      # was filed inside a project at that project's folder) — left its output at the project root
      # until the next sweep. That is up to 15 minutes on chunk, and on share/s3 there is no
      # `project_folder_intake` schedule at all (ProjectIntakeJob.sweep_all! declines on a
      # scannable backend), so the wait is on Library::ScanJob's own poll.
      #
      # THE SWEEP IS ALSO HOW A SAVE REACHES A PROJECT (structural redesign spec §7): it attaches every
      # file under the owning project's folder, and this door attaches nothing itself. The retired
      # current project used to attach every output to whichever project was current, whatever
      # folder the save had landed in.
      #
      # ONE SWEEP FOR THE WHOLE SAVE. Every file in a save shares `parent_node_id`, and .for_node
      # sweeps the OWNING PROJECT rather than the one node, so the first written file covers all of
      # them — calling it per file would re-sweep the same project N times for one request.
      #
      # AFTER record_source_links, AND NO LONGER BECAUSE A RULE SAYS SO. ProjectFolderIntake's
      # call-site rule binds a door that makes its OWN `file_attachments.create!` for these files —
      # that create! must come first, or it lands second on the sweep's identical row and raises
      # RecordNotUnique. This door made one until the current project's attach was retired, and makes
      # none now. record_source_links writes `maker_file_links`, which the sweep never touches and
      # which are keyed on node_id, which a filing move keeps — so either order is correct, and this
      # one means a link write that raises does so before the sweep has moved anything.
      intake_result = intake_project_folder(addon_files.first&.node_id)

      # @addon.key here, NOT states_key — this builds a ROUTE (back to this addon's own page), not a
      # data scope. The state was just filed under states_key above; conflating the two here would
      # send the user to the wrong addon's page after a states_key-diverging save.
      redirect_to tools_addon_path(@addon.key),
                  notice: project_intake_sentence("Saved “#{state.name}”", intake_result,
                                                  unfiled_by_conflict(intake_result, files.map(&:name)))
    end

    private

    # WHERE A SAVE STARTS (structural redesign spec §7, as slice 4's plan amended it). The bundle shows
    # this folder in its OWN "Save into" field and the user changes it there; this decides only where
    # that field begins. Five steps, first answer wins:
    #
    #   1. `?in=` naming a live folder of this user's (New ▸ <tool> from a folder sets it).
    #   2. `?file=` naming a live file of this user's (a file page's "Open in <tool>" sets it, host
    #      level 4): the folder that file sits in, MAPPED UP to its owning project's folder for step
    #      4's reason — a tool opened on `Projects/<slug>/models/part.stl` saves beside the project,
    #      where a same-name save meets the 409 question rather than the category folder's 422.
    #   3. `?state=` naming one of this tool's saved states: the folder its LATEST save's output lives
    #      in now. Every reopen link ("Edit in Boxes") already carries `state=`, so a revision starts
    #      where its file is and #resolve_placements' owned arm replaces it in place there.
    #   4. The folder of this tool's most recent live output, MAPPED UP to its owning project's folder
    #      when it sits inside one. The eager intake nudge files `Projects/<slug>/x.svg` into
    #      `design/`; a same-name save into `design/` is #refuse_taken_names!'s terminal 422, where the
    #      project root reaches #resolve_placements' 409 "save as revision 2" offer —
    #      test/system/box_revisions_test.rb's join test reaches that offer through this step.
    #   5. nil, the library root.
    #
    # NEVER SESSION OR USER STATE: this replaced the global current project, whose names
    # test/architecture_invariants_test.rb now forbids.
    def tool_destination_node_id
      return @tool_destination_node_id if defined?(@tool_destination_node_id)

      @tool_destination_node_id = destination_from_param || destination_from_file_or_outputs
    end

    # Step 1. A String only, for #find_addon_state's reason: `?in[]=a&in[]=b` arrives as an Array, and
    # `find_by(node_id: [...])` is an IN lookup answering whichever row the planner meets first.
    def destination_from_param
      id = params[:in]
      return nil unless id.is_a?(String) && id.present?

      current_user.nodes.present.find_by(node_id: id, kind: "dir")&.node_id
    end

    # Steps 2–5. Step 2 lives HERE and not as a third `||` operand, because the library ROOT is one of
    # its answers and nil is how this chain spells the root: a file at the root starts its tool at
    # the root, exactly as step 3's `[nil]` does for an output saved there, rather than falling
    # through to wherever a newer output went.
    #
    # THE FILE'S FOLDER MUST BE A LIVE DIR, asked of the request's own Maker::LibraryTree (one pluck,
    # already built for the picker) rather than a second query. A live file under a tombstoned folder
    # is reachable on share and s3 between a NAS reorganisation and the scan that tombstones its
    # children; `owning_project_folder` answers nil for that broken chain, and `|| parent` would then
    # start the tool INSIDE THE TOMBSTONE. A folder that is gone falls through, as a stale `?in=` does.
    def destination_from_file_or_outputs
      if (file = launch_file)
        parent = file.parent_node_id
        return nil if parent.nil?
        return owning_project_folder(parent) || parent if library_tree.dir?(parent)
      end

      destination_from_outputs
    end

    # Steps 3–5. `empty?`, NEVER `any?`: `[nil]` is the answer "its output is at the library root",
    # and `[nil].any?` is false — the spelling that turns a reopened box saved at the root into a
    # fall-through to step 4, which starts it in whatever folder a newer box went to.
    def destination_from_outputs
      if (state = find_addon_state(params[:state]))
        rows = latest_output_folder(addon_states.where(id: state.id))
        return rows.first unless rows.empty?
      end

      rows = latest_output_folder(addon_states)
      return nil if rows.empty? || rows.first.nil?

      owning_project_folder(rows.first) || rows.first
    end

    # `[]` when no live output exists, `[nil]` when the newest one sits at the library root, `[id]`
    # otherwise. `pluck` + `limit(1)` rather than `pick`, because `pick` answers nil for BOTH "no row"
    # and "a row whose folder is the root", and the caller must tell them apart.
    #
    # ONE STATEMENT. `[user_id, addon_key]` drives the states, `[addon_state_id, node_id]` the files,
    # `[user_id, node_id]` both node lookups. The folder is a LEFT join so an output at the root is
    # still a row, and a dead folder disqualifies its output rather than answering a tombstone's id.
    # `maker_addon_states.updated_at` orders the states because every save touches the state (create,
    # or `revision + 1`). Within a state, `maker_addon_files.revision DESC` takes an output its LATEST
    # save wrote over a row an earlier revision left behind (Maker::AddonState#files's order, spelled
    # in SQL). A file row's `updated_at` could not stand in for it: one save writes its rows one after
    # another, so newest-first would reverse that save's own order.
    def latest_output_folder(states)
      states
        .joins("INNER JOIN maker_addon_files ON maker_addon_files.addon_state_id = maker_addon_states.id")
        .joins("INNER JOIN nodes outputs ON outputs.user_id = maker_addon_states.user_id " \
               "AND outputs.node_id = maker_addon_files.node_id")
        .joins("LEFT JOIN nodes folders ON folders.user_id = outputs.user_id " \
               "AND folders.node_id = outputs.parent_node_id")
        .where("outputs.deleted = ? AND outputs.kind = ?", false, "file")
        .where("outputs.parent_node_id IS NULL OR (folders.deleted = ? AND folders.kind = ?)", false, "dir")
        .order(Arel.sql("maker_addon_states.updated_at DESC, maker_addon_states.id DESC, " \
                        "maker_addon_files.revision DESC, maker_addon_files.position ASC, maker_addon_files.id ASC"))
        .limit(1)
        .pluck(Arel.sql("outputs.parent_node_id"))
    end

    # The nearest folder at-or-above `folder_id` that a project claims, or nil. The walk is the
    # request's own Maker::LibraryTree (#show already builds it for the picker), so it costs one
    # pluck of the claimed folder ids and no query per level.
    def owning_project_folder(folder_id)
      chain = library_tree.ancestors_of(folder_id)
      return nil if chain.nil?

      claimed = current_user.maker_projects.where.not(folder_node_id: nil).pluck(:folder_node_id).to_set
      chain.compact.find { |id| claimed.include?(id) }
    end

    # THE `?state=` DEEP LINK, VALIDATED — the id of the saved item this page was opened for, or nil.
    #
    # UNKNOWN, ANOTHER USER'S, ANOTHER ADDON'S NAMESPACE, OR A VALUE THAT IS NOT ONE ID AT ALL, ALL
    # ANSWER nil AND THE PAGE RENDERS NORMALLY. A stale bookmark or a box the user has since deleted
    # must never 404 the tool: the id is a HINT about which item to open, not an authorization
    # decision — the opposite of what the same id means to #create and Tools::AddonStateRevisionsController,
    # which 404. See AddonDoor#find_addon_state, which states that opposition once and is why it decides nothing itself.
    # (It does NOT reject a merely ill-formed id — `1abc` casts to 1 and opens state 1; the same
    # method's last paragraph says why that is fine.)
    #
    # NO `blank?` SHORT-CIRCUIT, AND ITS REMOVAL IS MEASURED RATHER THAN TIDIED. An empty `?state=`
    # is "no hint", and `find_by(id: "")` was probed TWICE to return nil rather than raise — the
    # cast is `WHERE id = NULL`, so it is the adapter-independent answer, not a SQLite accident.
    # `blank?` therefore changed nothing observable and no test could tell it apart from its absence,
    # which is the definition of a guard that has never been shown to work; it cost seven lines of
    # comment to explain a line that did nothing. The save door's `present?` is the OPPOSITE case and
    # STAYS: there `""` must reach the CREATE branch, and swapping it turns every save a bundle makes
    # with an empty hidden field into a 404 — with a red mutation to prove it.
    def launch_state_id = find_addon_state(params[:state])&.id

    # THE `?file=` HINT (host level 4), VALIDATED — the live file of this user's that the tool was
    # opened on, or nil. A HINT EXACTLY AS `?state=` AND `?in=` ARE: a folder's id, a tombstone, a
    # stranger's file, an unknown id and a value that is not one id at all each answer nil, and the
    # page renders normally with `launch.fileId` null — a link that outlived its file (a bookmark, a
    # file since deleted) must never take the tool down. The id is never an instruction here: the
    # bundle reads the bytes through `host.files.read`, whose own 404 answers for a file that has
    # gone between the page and the read.
    #
    # A STRING ONLY, for #find_addon_state's reason: `?file[]=a&file[]=b` arrives as an Array, and
    # `find_by(node_id: [...])` is an IN lookup that RESOLVES — to whichever of the user's own files
    # the planner meets first, a file nobody named, which the bundle would then read and name its
    # output after. `kind: "file"` because a directory has no bytes to read and no name worth handing
    # over; `present` because a tombstone's bytes are in the trash.
    #
    # MEMOISED on `defined?`, not `||=`, because nil is the ordinary answer and must not be looked
    # up twice: #addon_ctx and #destination_from_file_or_outputs both ask.
    def launch_file
      return @launch_file if defined?(@launch_file)

      @launch_file = find_launch_file(params[:file])
    end

    def find_launch_file(raw)
      return nil unless raw.is_a?(String) && raw.present?

      current_user.nodes.present.find_by(node_id: raw, kind: "file")
    end

    # THE SDK's VIEW OF THE HOST, AS ONE SERIALIZED VALUE. Everything here is data the SERVER knows;
    # the two browser-side members of ctx (`chooseFolder`, which is a function, and the CSRF token,
    # which lives in a meta tag) are added by addon_controller.js. Splitting it that way keeps this
    # hash JSON-serializable and keeps the token out of a second place in the DOM.
    #
    # The nine legacy data attributes are NOT removed and this does not replace them — see the
    # compatibility rule in docs/addon-api-v1.md §6. This is an addition.
    def addon_ctx
      {
        apiVersion: Maker::Addons::Registry::API_VERSION,
        hostLevel: Maker::Addons::Host::LEVEL,
        capabilities: Maker::Addons::Host.capabilities,
        addon: { key: @addon.key },
        urls: {
          save: tools_addon_path(@addon.key),
          states: tools_addon_states_path(@addon.key),
          # A BASE, ending in "/" — a bundle builds `${service}/${path}` onto it. Derived from the
          # real route by service_base_url, never a literal.
          service: @service_url,
          # ALSO A BASE, for the same reason and by the same derivation: append one node id.
          # Emitted for EVERY addon, including one whose manifest does not declare `library:read` —
          # the URL is not the gate (the endpoint's own check is), and withholding it would make a
          # missing declaration surface as a broken SDK method instead of the 403 that names it.
          file: file_base_url,
          children: library_children_path,
          create: library_folders_path
        },
        defaultFolder: { nodeId: @default_parent_node_id, label: @default_folder_label },
        # WHICH SAVED ITEM THIS PAGE WAS OPENED FOR, from `?state=`. Resolved SERVER-SIDE so the
        # host validates ownership before the id reaches a bundle, and so a bundle never has to
        # learn the host's URL shape to read it — which is the reason ctx exists at all.
        #
        # ALWAYS PRESENT, `stateId` nil when there is nothing to open. A missing key reads as
        # `undefined` in JS and cannot be told apart from a host that predates this, which is the
        # same argument Host::CAPABILITIES makes for every capability value being a real boolean.
        #
        # A HASH RATHER THAN A BARE `launchStateId`, matching `defaultFolder` above: the blob names
        # a thing with a small object, so a key added inside it later is additive to a namespace a
        # bundle already reads rather than a new top-level name every bundle must learn.
        #
        # THE SDK NOW EXPOSES THIS WHOLE HASH as `host.launch` (app/javascript/maker/addon_sdk.js),
        # and its getter re-asserts the always-present rule from the other side — it answers
        # `{stateId: null, fileId: null, fileName: null, ...ctx.launch}`, so a bundle running against
        # a LEVEL-2 host, which sends no `launch` key at all, still reads an object rather than
        # `undefined`. Note the consequence for anyone changing this line: emitting the key but
        # dropping any of the three from inside it would NOT surface as a missing value on that
        # path, since the getter's default would silently supply the null. Keep all three here.
        #
        # `fileId` AND `fileName` (host level 4), from `?file=` through #launch_file — the file a
        # file page's "Open in <tool>" opened this tool on, or nil. THE NAME TRAVELS BECAUSE
        # `host.files.read` ANSWERS BYTES WITH NO NAME: a bundle needs it to tell `.stl` from `.obj`
        # and to name what it writes back, and the alternative — the bundle asking the host for a
        # node's name — is an endpoint that does not exist and a URL shape the SDK exists to hide.
        launch: { stateId: launch_state_id, fileId: launch_file&.node_id, fileName: launch_file&.name }
      }
    end

    # The base URL a bundle can reach its sidecar(s) through: append `service_name/path` and fetch.
    # Computed from the ACTUAL route (via placeholder substitution) rather than hand-duplicating its
    # pattern as a literal string, so a future change to the service route's shape cannot silently
    # desync this — the same reasoning as `merged_importmap` re-drawing from config rather than
    # mutating a shared map. A bundle names its own service (from its manifest) and appends it, so it
    # never has to know Rails' route shape at all, only string concatenation.
    #
    # The placeholders are synthetic and `delete_suffix` matches literally (not a regex), so this is
    # correct even in the degenerate case where an addon's own key collides with a placeholder.
    def service_base_url
      tools_addon_service_path(@addon.key, "__SERVICE__", "__PATH__").delete_suffix("__SERVICE__/__PATH__")
    end

    # The base a bundle appends ONE node id to. Same placeholder-substitution trick as
    # service_base_url and for the same reason: the shape of the route lives in config/routes.rb
    # exactly once, so changing it cannot silently desync a hand-copied literal here.
    def file_base_url
      tools_addon_file_path(@addon.key, "__NODE__").delete_suffix("__NODE__")
    end

    # THE (parent, name) PAIRS THE TARGET STATE ALREADY OWNS — what a revision is entitled to
    # overwrite, and nothing else. `{}` for a new box, which is what keeps every save that sends no
    # `state_id` byte-identical to today: publishing a bundle IS the addon deploy and Rails is never
    # rebuilt (§14c), so this door may never assume bundles moved with it.
    #
    # KEYED BY (parent, name) RATHER THAN BY node_id, because that is the question both collision
    # checks below actually ask — "is something already sitting at this destination?" A set of
    # node_ids would still need the destination lookup to compare against, and resolving them here
    # means ONE query for the whole save instead of one per file.
    #
    # A STALE ROW STILL COUNTS, and that is the rule rather than an exception to it. A state keeps
    # the AddonFile row of an output a later revision stopped emitting — Maker::Addons::LibraryOutput
    # #upsert_file! leaves it alone on purpose (§14c: a save door must not delete user bytes) — so a
    # revision that re-emits that old name replaces the file this same box produced.
    #
    # `.present` MATTERS: a tombstoned output is not a destination anybody can collide with, and
    # #refuse_taken_names!'s own query scopes the same way, so the two cannot disagree about what is
    # there. The `current_user` scope is defence in depth — `state` was already resolved through
    # `current_user.maker_addon_states` — kept because a node_id list is the one thing here that
    # came out of another table.
    def owned_destinations(state)
      return {} if state.nil?

      node_ids = state.files.pluck(:node_id)
      return {} if node_ids.empty?

      current_user.nodes.present.where(node_id: node_ids)
                  .pluck(:parent_node_id, :name, :node_id)
                  .to_h { |parent, name, node_id| [ [ parent, name ], node_id ] }
    end

    # THE LINEAGE OF A GENERATED FILE (stage 4, S4-8; story 3.2). Until now a tool's output knew
    # which SAVED ITEM produced it (maker_addon_files) and nothing knew which of the maker's OWN
    # files it was generated from — so a .scad and its 3MF sat in the library as strangers.
    #
    # ONE DOCUMENTED CONVENTION, PROBED RATHER THAN ASSUMED. `data` is opaque JSON this app stores
    # unexamined (#parse_data), and the openscad bundle writes the node id of the .scad the maker
    # picked as `data["node_id"]`, beside `source_name` (chaim354/tinkerex-addons,
    # addons/openscad/editor.js#stateData, 2026-09-07). The boxes and generators bundles write
    # `{generator, params}` and no node id at all, so this key cannot collide with theirs — a
    # bundled generator is a CATALOG KEY, not a file, and writes no link (plan decision 3). This is
    # the FIRST server-side reader of any bundle key — §14c's compatibility promise is why it reads
    # one key and refuses nothing.
    #
    # THE VALUE IS RESOLVED, NEVER TRUSTED: it arrives as user-supplied JSON, so a link is written
    # only when it names a LIVE FILE THIS USER OWNS. One query. A bundle that starts spelling
    # `node_id` differently therefore writes no links rather than wrong ones — the safe direction
    # for a fact a page will present as true.
    #
    # THE LINK IS WRITTEN UNASKED (plan decision 2): the panel's `×` on the output's own page is
    # what withdraws it, and an opt-in would live in the bundle repo rather than here.
    def record_source_links(state, addon_files)
      source_id = state.data.is_a?(Hash) ? state.data["node_id"].to_s : ""
      return if source_id.blank?
      return unless current_user.nodes.present.exists?(node_id: source_id, kind: "file")

      addon_files.each do |f|
        next if f.node_id == source_id

        current_user.maker_file_links.create!(from_node_id: f.node_id, to_node_id: source_id,
                                              kind: "derived_from")
      rescue ActiveRecord::RecordNotUnique
        # A REVISION REWRITES THE SAME NODE (LibraryOutput#upsert_file!), so the second save of one
        # design meets its own link — the ORDINARY case, since this writer fires on every save.
        # Maker::FileLink carries no uniqueness VALIDATION (only the index), so without this arm
        # that second save is a 500 on a request whose bytes already landed. The row already states
        # the fact; there is nothing to add and nothing to report. Rescued per file rather than
        # around the loop so one collision does not skip the outputs after it.
      end
    end

    # ALL THE NAMES, CHECKED BEFORE ANY BYTE IS WRITTEN — which closes two different defects.
    #
    # 1. CHUNK MODE HAD NO CLOBBER CHECK AT ALL. Share and S3 refuse a taken destination inside
    #    FileLayer#write, so saving the same output name twice there is a refusal; on chunk the
    #    same save SUCCEEDS TWICE and leaves two sibling nodes with the same name in one directory
    #    — POSIX-illegal the moment a device materializes that directory on a real mount. One
    #    condition must not have two answers across backends; that is the port's whole job.
    # 2. IT MAKES THE PARTIAL WRITE MUCH SMALLER. LibraryOutput writes files one at a time, so a
    #    collision discovered on file #3 has already put #1 and #2 into the library — and on
    #    share/s3 those bytes are real files a DB rollback cannot take back. Asking first means the
    #    common case fails before anything is written at all.
    #
    # A CHECK, NOT A LOCK — the same caveat §14a states for S3#write's head-then-put. Two
    # simultaneous saves of the same name can both pass here; share/s3 still refuse the loser at
    # write time (-> the same 422 via rescue_from), and chunk still permits it. Closing that
    # remaining window means server-side adjudication of sibling names, which §5 of the audit
    # explicitly rules out: the CLIENT adjudicates collisions by design, and a unique index on
    # (user, parent, name) would break its displacement model.
    #
    # Raises UnsupportedOperation rather than returning a flag so it lands on the one mapping in
    # AddonDoor, included at the top of this class — §14a: "the destination is taken" IS UnsupportedOperation, and a
    # second spelling of that answer is the exact drift that bullet was written about.
    #
    # AN OWNED DESTINATION IS EXEMPT, AND ONLY AN OWNED ONE. Hitting the file this same state
    # produced is what revising a design IS — naming the state is the consent — while a name held
    # by a file this state did not produce stays the terminal 422 it has always been, because no
    # `overwrite` can make somebody else's file the right thing to rewrite.
    #
    # THE EXEMPTION EXCLUDES ONE NODE, IT DOES NOT SKIP THE QUESTION — `except_node_id:` is the
    # parameter Maker::MoveNode.collision? has always had for exactly this, and it was being passed
    # nil. Skipping the query instead ("this state owns that (parent, name), so wave it through")
    # is not the same rule, and the difference is a live defect measured on chunk: two live
    # siblings sharing (parent, name) are reachable there, since Sync::Commit validates a manifest
    # exhaustively and the name not at all (§14a), so a device push can land one. With the check
    # skipped, that save answered 302, rewrote the node this state does NOT own and adopted it into
    # `state.files` — §14a's orphaning shape with the sign flipped. Excluding the owned node leaves
    # the stranger's node in the result set, so the answer is the 422 it should always have been.
    #
    # §14a DOES NOT ARGUE AGAINST THIS, WHICH IS WHERE THE FIRST READING WENT WRONG. Its rule
    # governs how a replace RESOLVES its target — `existing_at` by (parent, name) on chunk, because
    # chunk nodes have no `storage_path` — and says nothing about how a door decides a replace is
    # AUTHORIZED. #resolve_placements' arm 1 already does the identity comparison; this is the same
    # question, asked the same way, on the folder that arm cannot see.
    #
    # IT ALSO CLOSES ARM 2 WITHOUT ARM 2 CHANGING, and that composition is why arm 2 keeps its
    # cheaper `.key?`: arm 2 is only reachable once this check has passed, and passing it means
    # nothing but the owned node holds that (parent, name) — so `existing_at` there can only find
    # the owned node. Reorder the two and that stops being true.
    #
    # EXEMPTING HERE IS STILL ONLY HALF THE ANSWER, and the halves must move together: this check
    # asks about the PICKED folder, and #resolve_placements has to mark that same file
    # `replace: true` or the write lands as a CREATE. See arm 2 of its own note for what that
    # looked like when measured.
    # `owned` IS REQUIRED, NOT DEFAULTED, and that is the paragraph above made structural. A default
    # would let a future caller take half the pair — and the two halves fail in opposite directions,
    # so neither omission is a safe fallback: dropping it here fails toward a REFUSAL, dropping it
    # on #resolve_placements fails toward arm 2 never firing, which is the CREATE that puts a second
    # live node at one name on chunk. Both callers already pass it; the parameter is what stops the
    # rule from living only in prose.
    def refuse_taken_names!(files, parent_node_id, owned)
      taken = files.map(&:name).select do |name|
        Maker::MoveNode.collision?(current_user, parent_node_id:, name:,
                                   except_node_id: owned[[ parent_node_id, name ]])
      end
      return if taken.empty?

      raise FileLayer::UnsupportedOperation,
            "#{taken.map(&:inspect).join(', ')} already #{taken.one? ? 'exists' : 'exist'} in that " \
            "folder. Rename the save or pick another folder."
    end

    # Per file: where it should go and whether it replaces what is there. An EMPTY hash is "the
    # picked folder, create" — today's behaviour, and the answer for every save that is neither a
    # re-save into a project folder's root nor a revision landing on its own output.
    #
    # PER FILE, NOT PER SAVE, because one save can collide on some outputs and not others: the
    # boxes addon emits `<base>.svg` and `<base>-plan.svg` together, and a re-save can find the
    # first name taken in its category folder and the second free. That is why
    # Maker::Addons::LibraryOutput takes a per-file destination.
    #
    # TWO WAYS TO LAND ON A REPLACE, AND THE SECOND WAS FOUND BY MEASURING RATHER THAN BY READING:
    #
    #   1. THE CATEGORY FOLDER IS OCCUPIED. The destination is then the OCCUPANT'S OWN PARENT, not
    #      a folder this method resolves separately — there IS an occupant, so its parent is the
    #      category folder and it already exists. Nothing here mkdirs: a save that needs a folder
    #      made still lands at the picked folder and the sweep files it, exactly as before.
    #   2. THE PICKED FOLDER ALREADY HOLDS THIS STATE'S OWN OUTPUT. Maker::ProjectIntake
    #      .destination_for answers nil for anything that is not a project folder's own root, so the
    #      ordinary "re-save a box that lives in a plain library folder" — the mainline revision
    #      flow, and the dead end spec §1.3 is about — never reaches arm 1 at all. Without this arm
    #      such a file clears #refuse_taken_names!'s exemption and then lands as a CREATE: probed on
    #      chunk, that is a SECOND live node with the same name in the same directory, and on
    #      share/s3 the port's own clobber refusal turns the exemption straight back into the 422 it
    #      exists to remove. `owned: true` is a tautology inside this arm, since its condition IS the
    #      ownership test, and `folder:` is absent because that key exists only for the 409 body an
    #      owned placement never reaches.
    #
    # ARM 1 WINS WHEN BOTH APPLY, AND THAT IS THE CONSERVATIVE ANSWER RATHER THAN AN ACCIDENT OF
    # `if`/`elsif`. Both apply when the picked folder holds this state's own output while the
    # CATEGORY folder holds a stranger's file of the same name. Taking arm 1 there yields a 409
    # naming the category folder and writes nothing — the sweep's destination is where the file
    # would end up, so refusing to guess is right, and the user gets the question rather than a
    # silent replace of either file. Probed; do not "simplify" the order away.
    #
    # `owned` MARKS A COLLISION THE CALLER HAS ALREADY CONSENTED TO by naming this state. It still
    # sets `replace: true` — the write is a replace either way — and is what keeps
    # #render_would_replace from asking a question the `state_id` already answered.
    # `owned` IS REQUIRED HERE FOR THE SAME REASON — see #refuse_taken_names!'s note on the pair.
    def resolve_placements(files, parent_node_id, owned)
      files.map do |f|
        dest = Maker::ProjectIntake.destination_for(user: current_user, parent_node_id:,
                                                    name: f.name)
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
    # 409, NOT THE 422 #refuse_taken_names! RAISES, and a bundle needs the two kept apart: 422
    # (`unsupported_operation`) means "that name is taken where you asked" and never succeeds on
    # retry, while 409 means "this WOULD replace something — resend with overwrite and it will".
    # One is an error to report, the other is a question to ask.
    #
    # THE BODY NAMES EVERY COLLIDING FILE AND ITS FOLDER, so the dialog can say which output it is
    # about — a multi-file save that reported only a count would make the user guess.
    #
    # OLD BUNDLES DEGRADE HONESTLY. They branch on `res.ok` alone, so a 409 reads as "Save failed."
    # — no dialog, but also no silent second copy stranded at the project root, which is what they
    # got before. The dialog itself ships in the bundle repo.
    #
    # AN `owned` PLACEMENT IS NEVER ASKED ABOUT. Naming the state IS the consent, so asking again
    # would put a confirm dialog in front of the ordinary act of saving a design a second time.
    def render_would_replace(files, placements)
      return false if params[:overwrite].present?

      colliding = files.zip(placements).select { |_f, p| p[:replace] && !p[:owned] }
      return false if colliding.empty?

      render json: { error: "would_replace",
                     files: colliding.map { |f, p| { name: f.name, folder: p[:folder] } } },
             status: :conflict
      true
    end

    # ONE SAVE FILE, NORMALIZED OUT OF EITHER WIRE SHAPE. `bytes` is a String either way, so
    # everything downstream — the name checks, the collision checks, LibraryOutput — sees exactly
    # one shape and no branch.
    SaveFile = Data.define(:name, :content_type, :bytes)

    # Returns nil (-> 422) rather than raising, so a malformed or oversized payload is a routine
    # refusal instead of a 500.
    #
    # TWO WIRE SHAPES, ONE ORDERED LIST, AND THE JSON ARRAY IS ALWAYS THE LIST.
    #
    #   {name, content_type, body}  — today's shape. `body` is a String carried INSIDE the JSON
    #                                 field. Every published bundle sends this and it must keep
    #                                 working: publishing a bundle is the deploy and Rails is never
    #                                 rebuilt (§14c), so a host may never assume bundles moved.
    #   {name, part: "f0"}          — the bytes are a REAL multipart file part, posted alongside as
    #                                 `parts[f0]`. This is what makes binary output possible.
    #
    # WHY THE JSON ARRAY STAYS THE MANIFEST INSTEAD OF PARTS BEING THE LIST: order is load-bearing
    # (AddonFile#position, and `placements[i]` pairs a file with the destination resolved for it),
    # and a request carrying two collections has no ordering rule that is not implicit. One list,
    # one index, nothing to get wrong.
    #
    # THE NAME ALWAYS COMES FROM THE JSON ENTRY, NEVER FROM THE PART'S OWN filename. The SDK does
    # send a filename on the part (it makes the request readable in devtools) and this ignores it:
    # two sources for one value is the drift shape this file already carries scars from, and the
    # single source means valid_leaf_name? + ReservedNames below cover BOTH shapes with no second
    # copy. THE CONTENT TYPE IS THE OPPOSITE — for a part it comes FROM THE PART and is never
    # guessed from the name, which is spec §6.1's own words.
    #
    # A TEXT FILE'S CONTENT MUST NEVER TRAVEL AS A BARE MULTIPART TEXT FIELD, and that rule is the
    # reason there is no third shape here. multipart/form-data serialization NORMALIZES EVERY TEXT
    # ENTRY'S NEWLINES TO CRLF (the HTML standard's own encoding algorithm), which silently
    # corrupted a line-by-line sidecar payload once already (§14c, `service.post`). Both shapes
    # above are safe, for two different reasons worth keeping straight: a `body` inside the JSON
    # field is JSON-ESCAPED, so a "\n" is the two characters `\` and `n` on the wire and the
    # serializer has no newline to rewrite; and a `parts[…]` entry is a FILE part, which the same
    # algorithm transmits verbatim precisely because it is not a text entry. Add a shape that puts
    # raw file content in a plain field and you reintroduce the bug.
    def parse_files
      parsed = JSON.parse(params[:files].to_s)
      return nil unless parsed.is_a?(Array) && parsed.any? && parsed.size <= self.class.max_files

      # TWO PHASES, AND THE SPLIT IS THE POINT: sources are SIZED before any of them is read, so a
      # save over the cap is refused without the bytes ever entering the Rails heap. Read first and
      # the cap protects nothing it was written to protect.
      sources = parsed.map { |f| file_source(f) }
      return nil if sources.any?(&:nil?)
      # THE NAME CHECK, BACKEND-NEUTRAL AND BEFORE ANY WRITE. This used to be `f["name"].present?`,
      # which is not a filename check — it accepted "../../escape.txt", and on chunk (the main
      # deployment, and the one door with no name validation anywhere downstream) that produced a
      # live node with that name, bound for every device's mount. See Maker::MoveNode.valid_leaf_name?
      # for the full argument and why the guard belongs here rather than in the chunk adapter.
      return nil unless parsed.all? { |f| Maker::MoveNode.valid_leaf_name?(f["name"]) }
      # THE SECOND HALF OF THE SAME DOOR CHECK, and the two are always asked together: the line
      # above is SYNTAX ("is this a storable leaf at all"), this one is the library's own reserved
      # NAMESPACE. Identical asymmetry, identical reason it survived — share and s3 refuse these in
      # their own `observable!` inside #write, and chunk never calls the port at all, so a
      # `.DS_Store` / `.trash` / `.maker-tmp-x` output was a live node on the main deployment and a
      # 422 on the other two. See Library::ReservedNames for the probe table and for why the door
      # enforces the UNION of the two adapters' guards rather than their intersection.
      return nil unless parsed.none? { |f| Library::ReservedNames.reserved?(f["name"]) }
      # Within ONE save, too: #refuse_taken_names! asks the database, which cannot see two files
      # in this same batch claiming the same name — neither exists yet, so both pass and chunk
      # writes the duplicate pair itself.
      return nil unless parsed.map { |f| f["name"] }.uniq.size == parsed.size
      # SIZED, NOT READ — see the two-phase note above. `UploadedFile#size` is the tempfile's stat,
      # so a 900 MB part is refused for the price of a stat.
      return nil if sources.sum(&:size) > self.class.max_bytes

      parsed.each_with_index.map do |f, i|
        SaveFile.new(name: f["name"], content_type: sources[i].content_type, bytes: sources[i].bytes)
      end
    rescue JSON::ParserError
      nil
    end

    # ONE FILE'S BYTES AND THEIR DECLARED TYPE, RESOLVED BUT NOT YET READ. nil means refuse.
    #
    # `size` answers the cap without touching the bytes; `bytes` is called only after every check
    # has passed, exactly once per file, and only then does a part leave its tempfile.
    FileSource = Data.define(:content_type, :size, :reader) do
      def bytes = reader.call
    end

    def file_source(entry)
      return nil unless entry.is_a?(Hash)
      return inline_file_source(entry) if entry["part"].nil?

      part = uploaded_part(entry["part"])
      return nil if part.nil?

      # FROM THE PART, NEVER GUESSED (spec §6.1). A part whose type the browser left blank is
      # octet-stream — which is still the PART's answer, not an inference from the filename. The
      # JSON entry's own `content_type` is ignored for a part entry on purpose: one value, one
      # source. (The SDK stamps the author's declared contentType onto the Blob it builds, so an
      # author's choice still lands here — it just travels as the part's type rather than beside
      # it, where the two could disagree.)
      FileSource.new(content_type: part.content_type.presence || "application/octet-stream",
                     size: part.size, reader: -> { part.read })
    end

    def inline_file_source(entry)
      body = entry["body"]
      return nil unless body.is_a?(String)

      FileSource.new(content_type: entry["content_type"], size: body.bytesize, reader: -> { body })
    end

    # THE PART NAMED BY A JSON ENTRY, OR nil. TWO GUARDS, AND BOTH ARE ABOUT A CLIENT-SUPPLIED KEY
    # BEING USED TO INDEX A PARAMS HASH:
    #
    #   1. IT IS LOOKED UP INSIDE `parts[…]`, ITS OWN NAMESPACE, never at the top level of `params`.
    #      `part: "name"` at the top level would resolve to the state's own NAME — an ordinary
    #      String — and `part: "files"` to this very JSON blob. A namespace makes an addon unable to
    #      name anything but a part.
    #   2. THE VALUE MUST BE AN UploadedFile. A client can post `parts[f0]=hello` as a plain text
    #      field, and a String answers `#size` (CHARACTER count, not bytes — so it also mis-measures
    #      the cap) and has no `#read`, i.e. a 500 from inside the save. Refusing here makes it the
    #      routine 422 every other malformed payload gets.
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

    # The host's own pins plus the addon's, as ONE map — a document may only have one importmap, and
    # the browser honours only the first. Built per-request because the addon's pins vary; the host's
    # own pins are re-drawn from config.importmap.paths rather than mutating the shared
    # Rails.application.importmap, which is process-global and must not acquire addon entries.
    def merged_importmap
      map = Importmap::Map.new
      Rails.application.config.importmap.paths.each { |path| map.draw(path) }
      @addon.pins.each { |name, asset| map.pin name, to: tools_addon_asset_path(@addon.key, asset) }
      map
    end
  end
end
