# What every per-addon door under /tools/:key shares: the addon resolved from the route, the
# params-wrapping and port-refusal rules, and the one data scope every saved-state read and write
# resolves through. Included by Tools::AddonsController (the page and the save door) and the five
# resource controllers split out of it: Tools::AddonServicesController, AddonStatesController,
# AddonStateRevisionsController, AddonFilesController and AddonAssetsController.
module AddonDoor
  extend ActiveSupport::Concern

  included do
    before_action :load_addon

    # PARAMS WRAPPING OFF, AND THIS IS LOAD-BEARING FOR Tools::AddonServicesController RATHER THAN
    # TIDINESS. Rails 8
    # defaults `wrap_parameters format: [:json]` in the FRAMEWORK — there is no
    # config/initializers/wrap_parameters.rb in this repo, so grepping config/ for it finds nothing
    # and the behaviour reads as absent. It is not: ParamsWrapper MERGES a duplicate of the whole
    # body under a key derived from the controller's own name into `request.request_parameters`,
    # which is verbatim what the service proxy forwards to the sidecar. Probed, before and after: a
    # `{generator, params}` JSON body arrived at the proxy as
    # `{"generator"=>…, "params"=>…, "addon"=>{"generator"=>…, "params"=>…}}` — every sidecar call
    # carrying a second, complete copy of itself under a key no sidecar has ever heard of.
    #
    # It only bites now because `host.service.post` sends JSON; the old FormData body was multipart,
    # which ParamsWrapper does not touch, so this was inert until the transport changed and would
    # have shipped as a doubled request body on the boxes sidecar's every keystroke-debounced render.
    # boxes.py would tolerate the extra key, which is exactly why nothing would have reported it.
    #
    # Safe for the other actions by construction: wrapping only ADDS the duplicate, so nothing that
    # reads `params[:name]` / `params[:files]` (all multipart from the save door) loses anything.
    # There is no `Addon` model for it to have been wrapping FOR.
    wrap_parameters format: []

    # THE PORT'S REFUSALS, MAPPED ONCE — the gap FilesController's own rescue_from block warns
    # about, one controller over. This controller inherited none of that mapping, so every
    # condition the port answers routinely for an upload answered a 500 for an addon save: a
    # duplicate output filename on share/s3 is FileLayer::UnsupportedOperation (§14a: "a clobber is
    # UnsupportedOperation"), and an unmounted share is FetchError. Same condition, two answers,
    # one layer up — which is the shape §14a's clobber bullet and the TrashController incident both
    # describe, and which no adapter suite can see because the gap is in the CONTROLLER.
    #
    # JSON, NOT A REDIRECT-WITH-FLASH, and this is a correctness point rather than a style one: the
    # only caller is the bundle's `fetch(ctx.saveUrl, { method: "POST" })`, which branches on
    # `res.ok`. fetch FOLLOWS a 302, so answering an error the way Tools::AddonsController#create
    # answers success would
    # make a failed save arrive as `res.ok === true` and render "Saved." over a save that did not
    # happen. The status code has to carry the refusal. The body is there for the error contract
    # the addon API plan wants; today's bundles read only the status, which is why they currently
    # report a bare "Save failed."
    #
    # NotImplementedError is deliberately absent, per LibraryCapabilities: it is a wiring bug and
    # must stay a loud 500 (and it is a ScriptError, so rescue_from would not reach it anyway).
    rescue_from FileLayer::UnsupportedOperation do |e|
      render json: { error: "unsupported_operation", message: e.message },
             status: :unprocessable_entity
    end

    rescue_from FileLayer::FetchError do
      render json: { error: "fetch_error", message: "Couldn't reach your library. Try again." },
             status: :service_unavailable
    end

    # 422, NOT 404 — AND NOT FOR THE REASON THIS COMMENT USED TO GIVE. It said "NotFound here means
    # the save named a destination folder that no longer exists", which this door cannot produce:
    # Tools::LibraryFolders#chosen_parent_node_id resolves an unknown, stale or foreign
    # parent_node_id to nil BEFORE any port call, and nil means the library ROOT. That save answers
    # 302, succeeds, and quietly writes to the root — probed on all three backends, and documented
    # for addon authors in docs/addon-api-v1.md §5, which carries the consequence (a folderNodeId
    # persisted in an AddonState can name a folder that is gone, and nothing reports it).
    #
    # THE OTHER CAUSE WAS AN OUTPUT NAME THE LIBRARY SCAN COULD NEVER OBSERVE, AND IT IS NOW CLOSED
    # ONE LAYER EARLIER — read the two paragraphs together, because the second retires the first.
    # The `observable!` guard in FileLayer::Share and FileLayer::S3 (§14b's skip-list rule) refuses
    # ".DS_Store", "._x", "__MACOSX", ".Trashes", (at the library root) ".trash" and — on share only
    # — ".maker-tmp-x", because a file written to a path the scan skips is a ghost the Reconciler
    # can never pair. Those are all perfectly good LEAF names, so Maker::MoveNode.valid_leaf_name?
    # passed them, and each answered this 422 on share and s3 while CHUNK ACCEPTED THEM — the write
    # goes through Maker::Addons::LibraryOutput#write_chunk, which never calls the port at all. One
    # condition, two answers across backends, with the main deployment on the wrong side.
    #
    # Tools::AddonsController#parse_files now asks Library::ReservedNames.reserved? beside
    # valid_leaf_name?, at the door,
    # before any backend is chosen — so a reserved name is a routine `head :unprocessable_entity`
    # from #create on EVERY backend and no longer reaches this rescue on any of them. What that
    # leaves here is the TOCTOU below, alone.
    #
    # EVERY OTHER NotFound INSIDE #write IS CLOSED BEFORE IT, which is why this arm is narrow rather
    # than a catch-all: `leaf!` by valid_leaf_name? (strictly stricter), the path-escape guard by
    # `leaf!` in turn, `read_capped!` by MAX_FILE_BYTES (4 MB) sitting far under FileLayer::MAX_BYTES
    # (256 MB), and "parent is not a live directory" by chosen_parent_node_id having just resolved
    # that id against the user's own live dirs — which leaves it reachable only as a TOCTOU, a folder
    # tombstoned between those two lookups (a real window on share/s3, where Library::ScanJob
    # tombstones a folder removed on the NAS). Nothing AFTER the write can reach here either:
    # #record_source_links touches no port, #intake_project_folder rescues StandardError, and
    # Maker::ProjectIntake#place already rescues FileLayer::NotFound into a :not_found skip.
    #
    # THE MESSAGE STILL NAMES THE RESERVED-NAME CAUSE, DELIBERATELY LEFT WIDER THAN THE ARM. Its
    # "rename the output" clause is now belt-and-braces for this door — #parse_files gets there
    # first — but the sentence costs nothing, and narrowing it to the race alone would be a
    # user-facing change made on the strength of an unreachability argument, which is the kind of
    # argument §14e says to probe rather than trust. Prefer widening the arm's own test over
    # trimming the sentence. None of Tools::AddonsController#show, the asset, service, states or
    # revisions doors touches
    # FileLayer at all, so this arm covers those five vacuously.
    #
    # A 404 on a POST to the save endpoint would read as "this endpoint is gone", which sends an
    # addon author looking in entirely the wrong place; the honest answer is that the request was
    # refused.
    rescue_from FileLayer::NotFound do
      render json: { error: "not_found",
                     message: "Your library refused that write. Rename the output if it is named " \
                              "like a system file, or try again." },
             status: :unprocessable_entity
    end
  end

  private

  def load_addon
    @addon = Maker::Addons::Registry.find(params[:key])
    head :not_found unless @addon
  end

  # THE DATA SCOPE EVERY STATE READ AND WRITE IN THE ADDON DOORS RESOLVES THROUGH — and the claim
  # is exhaustive rather than a summary: `grep maker_addon_states` finds this line, comments, and
  # the join and order clauses of Tools::AddonsController#latest_output_folder — which names the
  # TABLE to join against a
  # relation it is handed, and is only ever handed one built from this method. Five sites today —
  # Tools::AddonStatesController#index lists, Tools::AddonStateRevisionsController#index and
  # Tools::AddonsController#launch_state_id look one up (both via #find_addon_state),
  # #destination_from_outputs reads outputs through it for where a save starts, and #create both
  # looks one up and CREATES one — with the next state-reading action making six.
  #
  # #create's create! IS THE SITE THAT MATTERS MOST, and it was the last to be converted: every
  # other caller merely fails to FIND a row if the scope drifts, while that one FILES rows under
  # the wrong key, where nothing would look wrong until a later read came up empty.
  #
  # SCOPED BY `states_key`, NOT `key`: `states_key` is the DATA scope while `key` builds routes.
  # They are the same value unless the manifest says otherwise (Maker::Addons::Registry#build),
  # which is how one addon can read another's saves — see the `states_key` comment there for what
  # that widens, and `states_key_permitted?` for who may ask. Scoping by `key` instead would let a
  # save under one addon append a revision to a state filed under another's namespace the moment
  # the two diverge, and would let a read answer from a bucket the write did not use.
  #
  # THE addon_key HALF IS A DATA-SCOPING RULE, NOT A BOUNDARY BETWEEN ADDONS — it decides which
  # bucket THIS request's own resolved addon (`@addon`, via `load_addon` off `params[:key]`) reads
  # from, and nothing more. It cannot stop a script from calling a DIFFERENT addon's own
  # `/tools/<other-key>/states` directly — no `states_key` needed — because nothing binds a request
  # to "the addon whose page is open"; a bundle is browser code running same-origin in the
  # authenticated session and can just ask (audit §2.1, `docs/AUDIT-2026-08-03.md`). What it does
  # enforce is that a manifest cannot redirect ITS OWN saves or reads into another addon's
  # namespace by declaration alone. THE `current_user` HALF IS THE REAL PROTECTION, keeping one
  # user's rows from a stranger's.
  def addon_states = current_user.maker_addon_states.for_addon(@addon.states_key)

  # ONE saved state by a client-supplied id, or nil.
  #
  # IT RENDERS NOTHING AND RAISES NOTHING, AND THAT IS THE WHOLE REASON IT CAN BE SHARED. THE
  # CALLER DECIDES WHAT A MISS MEANS, and the four callers do not agree: Tools::AddonsController
  # #create and Tools::AddonStateRevisionsController#index
  # answer 404 (there the id is an INSTRUCTION — where to write, whose history to serve — and
  # guessing wrong acts on the wrong row), while Tools::AddonsController#addon_ctx serves a null
  # `stateId` and renders
  # the page, and #destination_from_outputs falls through to the next step of where a save starts
  # (in both the id is a HINT about what to open, and a stale bookmark must not take the tool
  # down). This is the one place that opposition is written out; the callers point here.
  #
  # ** DO NOT MOVE A RENDER IN HERE. ** Folding #render_no_such_state into this method is the
  # tempting next step and it would SILENTLY INVERT the deep link's entire degrade promise: every
  # stale or deleted `?state=` bookmark would start 404ing the tool instead of opening it empty.
  # SILENTLY IS EXACT: #addon_ctx is called from the ACTION, not from the view, so the fold would
  # serve a plain 404 rather than the loud DoubleRenderError a view-time render would raise.
  # Nothing about the helper would look wrong afterwards — the caller that wanted the 404 would
  # still get one — which is precisely why the warning is here rather than left to be rediscovered.
  #
  # A STRING OR AN INTEGER, ALLOWLISTED, AND THE REFUSAL WAS PROBED RATHER THAN REASONED ABOUT.
  # `state_id[]=1&state_id[]=2` arrives as an ARRAY and `find_by(id: [...])` is an `IN`: before
  # this check it RESOLVED, to whichever of the user's own boxes the database returned first — a
  # design nobody named, with no error anywhere. Both scopes still held, so nothing was disclosed;
  # it is refused because it is SILENT, and on the save door it WRITES. Integer is on the list
  # because a JSON request body preserves JSON's types, so a caller posting `{"state_id": 5}`
  # would otherwise get a 404 whose message is a lie about a state that exists and is theirs. An
  # allowlist and not a `reject if Array`: a nested `state_id[a]=b` is a Hash, and naming the
  # shapes we accept covers it (and whatever the next one is) without a second probe.
  #
  # WHAT THE ALLOWLIST DOES NOT DO IS VALIDATE THE STRING, and the claim is worth stating exactly
  # rather than as "garbage answers nil". `ActiveModel::Type::Integer` CASTS, so `?state=1abc`,
  # `" 1 "` and `"1.0"` all resolve state 1. Harmless and deliberate: it is a bound parameter
  # inside both scopes, so there is nothing to inject and no row outside this user and this addon
  # to reach, and it is exactly what `find(params[:id])` does throughout Rails. Refusing it would
  # buy nothing and would make a hand-typed URL fail in a way no user could read.
  def find_addon_state(raw)
    return nil unless raw.is_a?(String) || raw.is_a?(Integer)

    addon_states.find_by(id: raw)
  end

  # 404 AND NOT A SILENT FALLBACK TO CREATING. An id that does not resolve is a bundle bug or a
  # stale tab, and creating a new box instead would file a revision of an existing design as an
  # unrelated one — the pile-up this whole feature exists to end, reintroduced by its own error
  # path. JSON with a real status for the same reason the rescue_from arms above use it: the only
  # caller is a `fetch` that branches on `res.ok`, and fetch FOLLOWS a 302, so answering an error
  # the way success is answered would report "Saved." over a save that never happened.
  #
  # ONE ANSWER FOR FOUR CAUSES — no such id, another user's, another addon's, and not one id at
  # all — deliberately, so this door cannot be used to report which state ids exist or who owns
  # them. Sibling of Tools::AddonFilesController#render_file_not_found, and note the two share the
  # `not_found` code
  # while meaning different things ("no such file" there, "no such saved item" here); anything
  # mapping these codes to exceptions has to key on the endpoint, not the string alone.
  def render_no_such_state
    render json: { error: "not_found", message: "No such saved item for this addon." },
           status: :not_found
  end
end
