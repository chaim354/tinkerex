module Maker
  # A folder directly under the library's `Projects/` that no project claims becomes a project.
  #
  # WHY A SWEEP RATHER THAN A HOOK PER DOOR — the same argument Maker::ProjectIntake and
  # Maker::ModelIntake make. A folder can reach `Projects/` several ways
  # (LibraryFoldersController#create, Library::Reconciler observing one someone made in
  # Finder, a device push landing on the sync server, Maker::MoveNode) and there is no funnel.
  # Hooking each is N sites that must agree, and an N+1th silently skips the rule. This reads
  # `nodes`, the catalog ALL THREE BACKENDS populate, so it covers every door and any future one.
  #
  # IT NEVER TOUCHES THE PORT. It writes maker_projects rows and READS `nodes` — the catalog all
  # three backends populate — to suggest each new project's kind (stage 4, S4-7); no mkdir, no
  # move, no bytes. That is what makes it identical on all three backends and testable without a
  # library on disk.
  #
  # Rules and reasoning: docs/invariants/project-intake.md.
  class ProjectDiscovery
    # What one run did.
    #
    # `created` IS THIS RUN'S DELTA, not the total, so a steady-state sweep reports 0 rather than
    # the number of projects the user has. `candidates` is how many adoptable folders survived the
    # filters, which is what makes :capped legible ("created 50 of 63") and is the only reason it
    # exists — there is deliberately NO per-reason skips breakdown, because the dominant "skip" is
    # ALREADY CLAIMED, which is the steady state and would print a number every tick meaning
    # nothing happened.
    #
    # `status` IS :ok, :capped OR :no_projects_folder — three values, where Maker::ModelIntake's
    # has two, because this sweep can decline for a reason that one cannot: a library with no
    # `Projects/` folder at all. SWITCH ON IT FIRST. `candidates` and `cap` are real values in
    # every branch, never sentinels, so a caller that reads `candidates: 0` without checking
    # `status` cannot tell "there is nothing to adopt" from "there is nowhere to look" — and only
    # the second is worth an operator's attention.
    RunResult = Data.define(:created, :candidates, :status, :cap, :names) do
      # `names` IS WHAT THIS RUN CREATED, in creation order — for a door that has a user in front
      # of it (stage 4, S4-6; story 1.1). `created` is a number and a number cannot answer "which
      # folders?", which is the only question a maker watching a scan actually has.
      #
      # A DEFAULT, so the :no_projects_folder construction below and any Result a test builds by
      # hand read as "created nothing" rather than raising. Library::Observation (observation.rb:53)
      # is this repo's precedent for the spelling; every member is named, because an anonymous
      # `**` forwarded through zsuper is a subtlety nobody should have to check.
      def initialize(created:, candidates:, status:, cap:, names: []) = super
    end

    # The ceiling on projects created in one run. ABSOLUTE, NOT A PERCENTAGE, for the reason
    # Maker::ProjectIntake::MAX_MOVES gives at length: the intended first run adopts 100% of what is
    # there, so a percentage would be guarding against success.
    #
    # TWO CAPS SINCE STAGE 4, S4-6, FOR THE REASON Maker::ProjectIntake CARRIES EAGER_MAX_MOVES
    # BESIDE MAX_MOVES: there is now an entry point inside a browser request. Until S4-6 nothing here
    # had one and this comment said "WHOEVER ADDS A NUDGE OWES THE SECOND CAP"; the chunk_remote
    # scan button (Projects::ScansController#pull_and_file) is that nudge — it runs a sweep
    # synchronously between the pull and the intake — and it pays with EAGER_MAX_PROJECTS below.
    # Found in review: the door shipped passing no cap, so one POST could create fifty projects and
    # enqueue fifty intakes inside the request. The recurring sweep and Library::ScanJob keep
    # MAX_PROJECTS; a capped eager run says "N of M; the rest on the next scan" and the next scan
    # is the sweep's, which finishes the job at its own ceiling.
    MAX_PROJECTS = 50
    EAGER_MAX_PROJECTS = 10

    # A BAD OVERRIDE FALLS BACK; IT DOES NOT CRASH THE JOB. `Integer("-5")` SUCCEEDS, so the rescue
    # below never sees a negative — and a negative reaches `first(-5)`, which raises
    # `ArgumentError: negative array size` deep inside a recurring job, long after the typo. Zero is
    # refused for the same reason: it discovers nothing, forever, silently.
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
      # ONE MOMENT FOR THE WHOLE RUN. These folders were discovered together, and a per-row
      # Time.current would make that legible nowhere while costing the same.
      now = Time.current
      # ONE TREE FOR THE WHOLE RUN (stage 4, S4-7). Maker::ProjectKind.suggest_for would otherwise
      # build a LibraryTree per candidate — one dirs pluck each, fifty of them at the cap. Shared,
      # the run pays that pluck once plus TWO queries per project it actually creates (the
      # listing's files query and its count), which is 100 in a first run and ZERO in the steady
      # state, where `created` is 0. BUILT LAZILY, ON THE FIRST CREATE: LibraryTree plucks eagerly
      # in its constructor, so a tree built before the loop cost the steady state a dirs pluck it
      # never read — every fifteen minutes per user on chunk_remote, once per scan on share and s3
      # (found in review). `||=` inside the loop keeps the sharing and makes a run that creates
      # nothing pay nothing; project_discovery_test.rb pins the steady state at zero tree plucks.
      tree = nil
      candidates.first(cap).each do |node_id, name|
        tree ||= Maker::LibraryTree.new(user)
        # THE FOLDER WAS CLAIMED SINCE THIS RUN LISTED IT (tinkerex#281): an adoption by hand can land
        # between #adoptable's claim set and this insert, and the partial unique index on
        # (user_id, folder_node_id) now refuses the second claim where two rows used to sit side by
        # side. SKIPPED, NOT RAISED — this is a recurring job with nobody there to read an error, the
        # folder has exactly the project it should, and the next run lists it as claimed anyway. The
        # `rescue` sits on the block so the folders after it are still adopted.
        user.maker_projects.create!(
          name:,
          # NOT #ensure_slug's derivation. A collision or a blank raises RecordInvalid inside a
          # recurring job, where nobody is there to read it — see Maker::Project.available_slug.
          slug: Maker::Project.available_slug(user, from: name),
          # THE FOLDER ALREADY EXISTS; this claims it. Calling #ensure_library_folder! would mint
          # `Projects/<slug>` as a side effect of merely looking — Projects::AttachmentsController
          # the relocate door's recorded bug, at library-sweep scale.
          folder_node_id: node_id,
          # THE MARK THIS SWEEP OWNS (stage 4, S4-6). Nothing else writes it, so a page reading
          # `discovered_at.present?` is reading "the app made this" and not a proxy for it.
          discovered_at: now,
          # WHAT THE FOLDER LOOKS LIKE (stage 4, S4-7; decision D4). Suggested ONCE, here, from the
          # files that are already in the folder — this sweep is the only door that has files in
          # front of it at creation time, since the web form mints an empty folder and has nothing
          # to read. Never re-derived afterwards: re-suggesting would silently rearrange a page the
          # maker may have arranged themselves, and nothing could tell the two apart.
          #
          # PART OF THE CREATE, not an update after it, which is what `suggest_for` taking a FOLDER
          # rather than a project is for — the project is never momentarily `other`.
          kind: Maker::ProjectKind.suggest_for(user:, folder_node_id: node_id, tree:)
        )
        created << name
      rescue ActiveRecord::RecordNotUnique
        next
      end

      RunResult.new(created: created.size, candidates: candidates.size,
                    status: capped ? :capped : :ok, cap:, names: created)
    end

    # NEVER MINTS `Projects/`. Calling Maker::LibraryFolder.ensure_path! here would create it on
    # every library that has never had one, as a side effect of merely LOOKING. A user with no
    # Projects/ folder is simply not swept.
    #
    # `parent_node_id: nil` IS the library root — the representation Library::Reconciler and
    # Maker::LibraryTree both use.
    def self.projects_root(user)
      user.nodes.present.find_by(parent_node_id: nil, name: Maker::ProjectFolders::ROOT,
                                 kind: "dir")
    end
    private_class_method :projects_root

    # MAY A FOLDER WITH THIS NAME BECOME A PROJECT? PUBLIC because it has THREE callers (stage 4,
    # S4-6): #adoptable (the sweep), Projects::AdoptionsController (the door) and the folder view's
    # menu gate in app/views/files/index.html.erb (the control that opens the door). A door or a
    # control that spells the rule itself is a second copy — the shape §14d names a service to end —
    # and one definition is what keeps the control from offering what the door refuses.
    #
    # THE DOT RULE IS THE WHOLE RULE, and its reason is `.git`: Library::OsClutter stops .DS_Store
    # and friends from ever becoming nodes, but `.git` IS THE ONE SKIP THAT KEEPS ITS ENTRY (§14b),
    # so without this a repository checked out at the Projects/ root — or picked in the folder view
    # — becomes a project literally titled ".git".
    #
    # A BLANK NAME IS REFUSED TOO, and that arm is the DOOR's, not the sweep's: `Node` validates
    # `name` presence, so `adoptable` can never see one, but Projects::AdoptionsController hands
    # this whatever a node row holds and a project named "" would fail Maker::Project's own
    # presence validation — a RecordInvalid at the user instead of a sentence. Refusing here keeps
    # the answer in one place. (Written this way because `nil.to_s.start_with?(".")` is FALSE, so
    # the dot rule alone answers "yes, adoptable" for nil.)
    def self.adoptable_name?(name) = name.to_s.present? && !name.to_s.start_with?(".")

    # EVERY FOLDER THIS SWEEP OWNS BY POSITION — adopted already or not yet — and UNCAPPED.
    # [[node_id, name], ...] in the ORDER BY node_id that makes a capped run reproducible (#adoptable
    # inherits it). PUBLIC because Maker::ModelIntake.claimed_folders asks it (F-S07-1, 2026-10-19).
    #
    # The model catalog used to count only the projects that EXISTED when it ran, and left "discovery
    # will adopt this" to running discovery first. Sequencing failed three ways: MAX_PROJECTS caps
    # this sweep even inside Library::ScanJob's own sequence; on chunk_remote discovery and the
    # catalog are independent schedules; and the changelog pull can land between them. A folder
    # past the cap became ONE auto model and was adopted on the next run — a project AND a model
    # until someone ran `rake models:prune`. A positional claim always becomes a real one (archiving
    # keeps the claim; a v1 hard delete is re-adopted), so the catalog may treat "not yet" as
    # "claimed".
    #
    # THE RULE LIVES HERE, AND #adoptable IS THIS MINUS WHAT IS ALREADY CLAIMED. Anything that decides
    # what this sweep will EVER adopt belongs in this method — the depth limit, the dot rule, a
    # tombstone, and any refusal added later — so the catalog follows it instead of keeping a second
    # copy. A path test in Maker::ModelIntake would claim `.scratch`, which no project can ever hold,
    # and hide it from the catalog forever.
    #
    # UNCAPPED ON PURPOSE: a cap here reopens exactly the hole this closes. `root:` is #for_user's,
    # which has already looked the root up; every other caller omits it.
    def self.positional_claims(user, root: projects_root(user))
      return [] unless root

      # DIRECT CHILDREN ONLY. `Projects/desk-lamp/models/` is a category subfolder
      # Maker::ProjectFolders created, and adopting it would mint a project named "models" inside a
      # project. A project folder is `Projects/<name>` and nothing deeper.
      #
      # DOT-FOLDERS ARE SKIPPED, VIA `.adoptable_name?` — the ONE definition of that rule, which
      # Projects::AdoptionsController shares (stage 4, S4-6). Its reason (`.git` keeps its node)
      # lives there rather than being restated here, so a change to the rule cannot leave a stale
      # argument behind in this method.
      user.nodes.present
          .where(parent_node_id: root.node_id, kind: "dir")
          .order(:node_id)
          .pluck(:node_id, :name)
          .select { |_node_id, name| adoptable_name?(name) }
    end

    # [[node_id, name], ...] in DETERMINISTIC order, so a capped run is reproducible and the next
    # run continues where this one stopped instead of re-rolling the dice.
    def self.adoptable(user, root)
      # UNSCOPED, AND THAT IS THE ENTIRE DISMISSAL MECHANISM. Archiving a project leaves
      # folder_node_id intact, so an archived project still claims its folder and this passes over
      # it. Filtering archived rows out HERE is exactly how a dismissed thing comes back —
      # docs/invariants/model-intake.md records the identical mistake for the `catalogued` scope.
      # THE ROW IS THE MEMORY.
      claimed = user.maker_projects.where.not(folder_node_id: nil).pluck(:folder_node_id).to_set

      positional_claims(user, root:).reject { |node_id, _name| claimed.include?(node_id) }
    end
    private_class_method :adoptable
  end
end
