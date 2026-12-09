# THE PER-USER SWEEP AND ITS TWO CAPS — Project::Intake's entry points (.for_user, .for_node,
# .for_project), the count both caps are taken against (.inbox_count), and the caps themselves.
# Moved out of app/models/project/intake.rb verbatim; the instance that sweeps ONE project is
# still Project::Intake itself, and every rule here is docs/invariants/project-intake.md's.
module Project::Intake::Run
  extend ActiveSupport::Concern

  # What one USER's whole intake run did. The cap is a property of the RUN, so its refusal lives
  # here rather than on Result: a single project cannot know whether the run as a whole is
  # implausible.
  RunResult = Data.define(:results, :status, :inbox_total, :cap)

  # The default ceiling on files filed in one PERIODIC, UNATTENDED run — .for_user (the 15-minute
  # sweep / a chunk deployment's ProjectIntakeJob, or Library::ScanJob's post-reconcile
  # call on share/s3). See .for_user for why it is an absolute count rather than a percentage.
  #
  # NOT THE CAP A WEB REQUEST USES — see EAGER_MAX_MOVES just below. Two constants that both
  # answer "how many files get filed" is exactly the shape a future reader collapses into one, so
  # the distinction is recorded at both definitions: this one bounds CHURN across a run nobody is
  # waiting on (SQLite has no statement timeout; a NAS or a bucket does not care how long a
  # background job takes), EAGER_MAX_MOVES bounds LATENCY inside a request a browser IS waiting
  # on. Measured, not assumed, ON CHUNK MODE / LOCAL SQLITE: 200 loose files already at a project
  # root costs 2,425 queries and ~340 ms to file with zero network latency (see the query-count
  # test below) — fine once every 15 minutes in a background job, not fine stacked onto the
  # response time of every single upload into a project with any kind of backlog. See
  # EAGER_MAX_MOVES's comment for the SCOPE of that number: it is real, but it is one backend's
  # metadata cost, not a bound on what this class costs everywhere.
  MAX_MOVES = 500

  # The ceiling .for_node uses INSTEAD OF MAX_MOVES — deliberately a different constant, a
  # different env var, and a much smaller default, because .for_node is the only entry point this
  # class has that can run INSIDE a web request (FilesController's eager nudge, Task 11) rather
  # than an unattended background job. Reusing MAX_MOVES here would let a single upload's response
  # wait on the cost described in that constant's comment, and a 200-file backlog is not exotic —
  # the Printables zip importer drops a whole bundle into a project in one request.
  #
  # THE DEFAULT IS EVIDENCE-BASED BUT NOT EVENLY EVIDENCED ACROSS BACKENDS, and that is worth
  # stating plainly rather than leaving implicit in a number. MAX_MOVES' comment's 2,425-queries/
  # ~340ms figure is CHUNK-MODE METADATA COST ON LOCAL SQLITE WITH ZERO NETWORK LATENCY — real,
  # and the evidence this default is an improvement over reusing MAX_MOVES, but it is the
  # CHEAPEST of the three backends this cap governs, not a bound on what filing costs on the other
  # two:
  #
  #   - S3: FileLayer::S3#move is THREE SEQUENTIAL, UNBATCHED NETWORK CALLS per file —
  #     object_exists? (a HEAD), copy! (a COPY), then delete_object (a DELETE); verified by
  #     reading the method, not assumed. At this cap's default that is 25 * 3 = 75 sequential S3
  #     API calls inside one browser-facing request. docs/r2-migration.md / the record (CLAUDE.md §11)
  #     measured ~85–205 ms per comparable call against a real R2 bucket, so at the low end alone
  #     that is several seconds an upload's response would sit waiting on.
  #   - Chunk: filing N files fires N synchronous Sync::LibraryChannel.broadcast_change calls (one per
  #     Sync::Mutation.apply inside Node::Move#chunk_move) PLUS one more per category subfolder
  #     Library::Folder.ensure_path! has to create along the way — verified directly: 25
  #     same-category files (all .stl, one new folder) broadcast 26 times, 25 files split across
  #     two categories (two new folders) broadcast 27, both measured at ~43–50 ms on local SQLite
  #     with no contention. Sync::LibraryChannel's own header states the intent this pattern strains
  #     under load: "Coarse (one event per commit) — never per-operation." Each broadcast's
  #     Sync::Mutation.apply also takes the user-row lock in User#next_seq! (a Postgres FOR
  #     UPDATE) inside its own transaction — a serialization point this local-SQLite-with-no-
  #     contention number cannot speak to; it was never positioned to measure write contention on
  #     managed Postgres, and does not claim to.
  #
  # THE DEFAULT STAYS 25 ANYWAY. It is a large, evidenced improvement over reusing MAX_MOVES (500)
  # regardless of backend; it fails toward SLOW rather than WRONG on every one of the three (a
  # project over the cap still attaches — always — and simply waits for the periodic sweep to
  # file; see .for_node); and it is operator-tunable per deployment via
  # PROJECT_ORGANIZE_EAGER_MAX_MOVES. An S3 deployment expecting large backlog uploads is the one
  # where an operator should consider tuning it DOWN from 25, not up — the arithmetic above is
  # the reason, left as arithmetic on purpose rather than a second, S3-specific constant this
  # class does not have the evidence to pick a number for.
  #
  # A LOW-TENS DEFAULT keeps the synchronous path cheap on the backend it was measured against:
  # the attach half is always O(new files) regardless of this cap (see .call's ordering), and
  # filing a couple dozen files is a couple dozen Node::Move calls, not a couple hundred —
  # while staying large enough that the ordinary case, a handful of files dropped into a folder,
  # files itself immediately without ever touching this ceiling.
  #
  # OVER THIS CAP: attach still runs (always — see .for_node), filing does not, and the PERIODIC
  # sweep (MAX_MOVES' run) picks up the backlog on its own schedule. That is the SAME
  # durable-now/best-effort-later split .for_user already applies to MAX_MOVES; this constant does
  # not introduce a new policy, it gives the existing policy a cheaper threshold for the one caller
  # that cannot afford the expensive one.
  EAGER_MAX_MOVES = 25

  # THE S3 DEFAULT, because 25 was measured on chunk/local-SQLite and is NOT an even bound across
  # backends — the comment above already said so and then left the number the same on all three.
  # FileLayer::S3#move is three sequential, unbatched network calls per file (a HEAD, a COPY, a
  # DELETE), so 25 eager moves is 75 sequential S3 round-trips inside one browser-facing request:
  # at the ~85–205 ms per call this repo measured against a real R2 bucket, six to fifteen seconds
  # an upload's response sits waiting. 5 keeps the same shape of promise (a handful of files
  # dropped in a folder file themselves immediately) at roughly a second instead.
  #
  # ASKS THE ADAPTER'S CLASS, DELIBERATELY, and it is worth saying why that is not the Phase 3 trap
  # §14b records. That trap was a GATE — `is_a?(Share)` decided WHETHER to index, so an
  # unrecognized backend was silently skipped and an s3 library was never indexed at all. This is a
  # THRESHOLD, and the property it keys on ("one move here is three network round-trips") is not
  # a capability any adapter declares. An unrecognized backend falls through to 25, i.e. today's
  # behaviour on every backend — it fails toward SLOW, never toward silence or data loss.
  EAGER_MAX_MOVES_S3 = 5

  class_methods do
    # WHETHER A FILE IN A PROJECT'S `other/` IS RE-SORTED: its extension now has a rule naming some
    # other folder. `other/` is where the sweep puts a file it has no rule for, so a file there that
    # has a rule since is the app's own earlier "don't know" — `.mage` was filed into `other/` on
    # 2026-09-06 and given `cnc/` the next day, and sat in `other/` on the share from then on.
    #
    # BY NAME ALONE, here and in #call's selection, so the caps below count exactly the set #call
    # files. A `.zip` is never opened to decide; #place may still send a selected board zip to pcb/.
    def resortable?(rules, name)
      rules.fetch(Project::Folders.ext_of(name), Project::Folders::OTHER) !=
        Project::Folders::OTHER
    end

    # How many files a sweep of these project folders would file: the loose files at their roots
    # plus the .resortable? ones directly inside their `other/`. .for_user and .for_node take their
    # caps against this BEFORE the first move. The rules are read only when some `other/` holds a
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

    def for_project(user:, project:, dry_run: false, move: true)
      new(user:, project:, dry_run:, move:).call
    end

    # Sweep every one of this user's projects that HAS a folder, under one shared cap.
    #
    # THE CAP IS ABSOLUTE, NOT A PERCENTAGE, and Library::Reconciler's mass-deletion guard is the
    # wrong model here — which is worth saying because copying it looks like the safe choice. A
    # percentage needs a denominator, and the only honest one is "files currently at project roots",
    # of which the intended first run files 100%. A percentage would be guarding against SUCCESS.
    # The diagnostic number is the raw count: 40 files at project roots is a few projects, 40,000 is
    # a misconfiguration.
    #
    # IT IS PER RUN, NOT PER PROJECT. A per-project cap of 500 lets fifty projects move 25,000 files
    # without ever tripping — it would bound the wrong thing, since the blast radius that matters is
    # the churn ONE run produces on the NAS or on the changelog.
    #
    # OVER THE CAP, THE ATTACH STEP STILL RUNS. The two halves have different costs: an attach
    # writes a row and moves no bytes, so there is nothing to be careful about, and withholding it
    # would deny the harmless half of the feature out of concern for the other. That is the
    # durable/best-effort split applied to the guard itself.
    #
    # IT ANSWERS A STATUS AND DOES NOT RAISE FOR THE CAP TRIP, unlike Library::Scanner::UnsafeScan,
    # for two reasons — and the second is the load-bearing one. A cap trip on a big first run is an
    # EXPECTED outcome, not a malfunction (Project::Attacher's argument for every move outcome
    # being a symbol: "each one is a normal thing that happens to a user's library"). And on share/s3
    # this is called at the END of Library::ScanJob#perform, where there is no transaction — so a
    # raise would fail a job whose scan had ALREADY SUCCEEDED AND COMMITTED, telling an operator the
    # library did not index when it did. A guard must not lie about which operation it stopped.
    #
    # THAT CLAIM IS SCOPED TO THE CAP TRIP, NOT TO A MALFORMED CAP — the two are different failure
    # modes and only one of them is an expected outcome of a healthy run. A non-numeric
    # PROJECT_ORGANIZE_MAX_MOVES DOES raise, uncaught, out of .max_moves below, deliberately: see its
    # comment for why that stays a raise rather than a silent fallback.
    #
    # WHAT IT DOES NOT PROTECT AGAINST, so it is not mistaken for covered: it bounds VOLUME, not
    # correctness. There is no data loss to guard — node_id never changes (the port's stated
    # promise), so every attachment, BOM link and tag survives a move, and the move is reversible by
    # dragging the file back. That asymmetry is exactly why a count suffices here where a percentage
    # of the library was necessary there.
    def for_user(user:, dry_run: false, cap: nil)
      cap ||= max_moves
      projects = user.projects.where.not(folder_node_id: nil).to_a

      # ONE COUNT for the whole run's inbox (.inbox_count — the roots plus what `other/` no longer
      # holds, a fixed handful of queries however many projects there are), and it is what makes
      # "checked before the first move" true. An observer cannot decide this per project: the cap
      # is a property of the run.
      #
      # THIS IS ALSO THE ONLY RunResult.new CALL IN THE METHOD, DELIBERATELY — an earlier version
      # short-circuited `projects.empty?` with a second, separately-worded construction that
      # hardcoded `status: :ok`. There was nothing to save: `parent_node_id: []` already makes
      # ActiveRecord short-circuit to a NullRelation (zero SQL), so the empty case flows through the
      # very same arithmetic below for free. Splitting it cost correctness for no speed — under a
      # negative cap, "zero projects" and "one project with an empty inbox" are the SAME real
      # situation (nothing to file) but disagreed on `status`, because 0 > cap is true in both yet
      # only one of them ever reached that comparison. One construction site cannot disagree with
      # itself. Pinned by the "zero-projects and zero-loose-files agree" test below.
      inbox_total = inbox_count(user, projects.map(&:folder_node_id))

      # A dry run never refuses — seeing this number is the entire reason to run one.
      refused = !dry_run && inbox_total > cap
      # ONE NUDGE FOR THE WHOLE USER SWEEP. #call already batches its own run; wrapping the loop
      # here makes those batches JOIN (Sync::LibraryChannel.batch is a no-op when one is already open for
      # the same user), so fifty projects emit one message instead of fifty. Without this the
      # per-project batching would still be a 50x improvement and a 50x remaining waste.
      results = Library::Broadcast.batch(user) do
        projects.map do |project|
          [ project, for_project(user:, project:, dry_run:, move: !refused) ]
        end
      end

      RunResult.new(results:, status: refused ? :refused_too_many_moves : :ok, inbox_total:, cap:)
    end

    # Intake for the project that owns ONE node — the eager nudge's entry point, so a web upload
    # into a project folder attaches and files itself NOW rather than at the next sweep, which would
    # read as broken. Answers nil when the node is not under any project folder.
    #
    # A THIRD RETURN SHAPE, EASY TO MISS: if the node resolves to a project whose folder has since
    # been tombstoned, this answers a Result with status: :no_folder — NOT nil. Inherited from
    # for_project/live_folder rather than new here, but undocumented at this entry point until now.
    # A caller that only checks `result.nil?` would read a dead folder as "nothing to do" instead of
    # a Result it still needs to inspect.
    #
    # It sweeps the whole owning project rather than just this node. That is deliberate: the policy
    # is identical, the work is bounded by one project's inbox, and a single-file path would be a
    # second copy of the two steps — the thing this class exists to avoid having.
    #
    # IT APPLIES ITS OWN CAP — EAGER_MAX_MOVES / .eager_max_moves, NOT MAX_MOVES / .max_moves —
    # SCOPED TO THIS PROJECT'S OWN INBOX, the only count this entry point can honestly take, since
    # one node names one project and nothing here sees the rest of the user's library. See
    # EAGER_MAX_MOVES's comment for why this entry point needs a cap of its own rather than reusing
    # for_user's: this is the one caller that runs INSIDE a web request. What the scoping guarantees
    # is unchanged by that split: a SINGLE project's inbox cannot be drained past the cap one upload
    # at a time — each call re-checks that project's own count before moving anything, so a project
    # already sitting over the cap stays refused across repeated uploads into it.
    #
    # WHAT IT DOES NOT GUARANTEE: for_user's run-level total — and splitting the two caps apart
    # (Task 11 Part A) makes that MORE true, not less. for_node checks ITS PROJECT'S inbox against
    # EAGER_MAX_MOVES (a request-latency budget); for_user checks the WHOLE RUN's inbox against
    # MAX_MOVES (a per-run churn budget). Different counts, against different numbers, for different
    # reasons — neither tells you anything about the other. A project sitting at, say, 30 loose
    # files is over for_node's own cap (an eager upload into it only attaches) while nowhere near
    # for_user's 500 (the periodic sweep files it without complaint next time it runs). That is not
    # a bug to fix here: reproducing the whole-run total would mean scanning every other project on
    # every single upload, a cost this eager path is not meant to pay — and even if it did, MAX_MOVES
    # would be the wrong number to compare against, since the two methods are not protecting the
    # same resource.
    def for_node(user:, node:)
      project = owning_project(user, node)
      return nil unless project

      inbox = inbox_count(user, [ project.folder_node_id ])
      cap = eager_max_moves
      if inbox > cap
        Rails.logger.warn("Project::Intake: attaching but NOT filing #{project.slug} — " \
                          "#{inbox} files to file is over the #{cap}-file eager cap. The periodic " \
                          "sweep will file the rest on its own schedule; raise " \
                          "PROJECT_ORGANIZE_EAGER_MAX_MOVES to file more inline.")
      end
      for_project(user:, project:, move: inbox <= cap)
    end

    # READ PER CALL, never frozen into a constant at boot. The refusal's log line names this
    # variable as the operator's way out, and a value fixed at boot makes that advice false inside a
    # running process and unreachable from a test — which is how an escape hatch rots shut. That is
    # Library::Reconciler#max_delete_pct's recorded lesson, and it applies verbatim. One ENV fetch
    # per run costs nothing.
    #
    # Integer() RAISES, UNCAUGHT, ON A NON-NUMERIC VALUE — inherited verbatim from
    # Reconciler#max_delete_pct, and deliberately not rescued: a malformed cap is an operator
    # configuration error that should be loud, not one this method should paper over with a default
    # the operator never chose. That is a different failure mode from .for_user's cap-trip status —
    # see its comment just above. Also inherited, also worth knowing before it surprises someone: a
    # zero-padded value parses as OCTAL (`Integer("0500") => 320`, not 500).
    def max_moves
      Integer(ENV.fetch("PROJECT_ORGANIZE_MAX_MOVES", MAX_MOVES.to_s))
    end

    # THE SAME MECHANICS AS .max_moves, FOR THE SAME REASONS — read per call (not frozen at boot),
    # Integer() raises uncaught on a malformed value (including the zero-padded-octal gotcha) —
    # not repeated verbatim here; see .max_moves' comment just above for the full argument, which
    # applies to this method unchanged.
    #
    # WHAT IS DIFFERENT IS WHICH CALLER READS WHICH VARIABLE, AND THAT IS THE WHOLE POINT: .for_user
    # (and .for_project) never read PROJECT_ORGANIZE_EAGER_MAX_MOVES, and .for_node never reads
    # PROJECT_ORGANIZE_MAX_MOVES. See EAGER_MAX_MOVES's comment for why collapsing the two would be
    # wrong, and project_intake_test.rb's independence tests for proof rather than assertion —
    # setting one variable and checking the OTHER method's behaviour is untouched.
    #
    # NAMED "eager", NOT "sync" — deliberately avoiding this codebase's other, precisely-defined
    # sense of that word (Capabilities#syncable? — "this backend IS the chunk/sync engine"). What
    # selects this cap is which CONTROLLER ACTION is running (the eager nudge vs. the periodic
    # sweep); a reader primed by capabilities.rb could otherwise misread "sync" here as meaning the
    # chunk backend, which it does not.
    #
    # THE DEFAULT IS NOW BACKEND-AWARE, AND THIS COMMENT USED TO SAY IT WAS NOT. It read "it applies
    # identically on all three backends ... never on which backend is current", which was true of
    # the code and wrong about the world: EAGER_MAX_MOVES_S3 explains why 25 sequential moves cost
    # ~1 s on chunk and 6–15 s on S3. An ENV override still wins on every backend, so an operator
    # who has set PROJECT_ORGANIZE_EAGER_MAX_MOVES keeps exactly what they set.
    def eager_max_moves
      default = FileLayer.current.is_a?(FileLayer::S3) ? EAGER_MAX_MOVES_S3 : EAGER_MAX_MOVES
      Integer(ENV.fetch("PROJECT_ORGANIZE_EAGER_MAX_MOVES", default.to_s))
    end
  end
end
