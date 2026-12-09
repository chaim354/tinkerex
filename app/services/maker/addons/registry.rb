module Maker
  module Addons
    # Addons are declared by MANIFESTS fetched from the addon source (Maker::Addons::Source), not
    # listed here — that is what lets an addon ship without editing this repo, and what makes
    # republishing a bundle the deploy.
    #
    # `available?` is retained from the frozen-hash design and still earns its place: an addon that
    # builds but cannot run here (`min_host`, an unconfigured service) greys out rather than 500ing.
    # A manifest that does not build at all — malformed, or an api_version we don't speak — is
    # SKIPPED instead, never greyed, and `Registry.problems` says why (`Registry.problem_with`).
    # Either way, one bad addon must never take /tools down.
    Addon = Data.define(:key, :title, :icon, :description, :entry, :pins, :services, :layout,
                        :states_key, :version, :author, :license, :homepage, :permissions,
                        :min_host, :shares_states_with, :service_timeouts, :opens, :category) do
      # NO LONGER HARDCODED TRUE. It was, for as long as a registered addon was by definition
      # fetchable; `min_host` gives it a second, real answer — an addon can be perfectly fetchable
      # and still ask for a host this deployment does not have. The gallery already had the
      # unavailable branch waiting.
      def available? = unavailable_reason.nil?

      # A REASON, NOT A BOOLEAN, because the gallery previously hardcoded "Not configured on this
      # deployment" as the only explanation there could be. A too-new addon greying out under that
      # label would send an operator to check env vars that are fine.
      #
      # TWO ARMS, AND THE SECOND IS A REGRESSION FIX RATHER THAN A NEW FEATURE. Until openscad
      # migrated, the /tools gallery greyed its hardcoded card out by asking
      # `OpenscadClient.configured?` — an env check written into the view. That card is gone and
      # nothing replaced the check, so an addon declaring a service this deployment has no URL for
      # rendered ENABLED and clickable: the bundle mounted, its first `host.service.*` call 404'd
      # (Tools::AddonServicesController#proxy head(:not_found) on a nil URL), and the user got a broken
      # page instead of a greyed tile with a sentence. `boxes` already had this hole and it was
      # unobserved only because every leg that serves addons happens to set BOXES_SIDECAR_URL.
      #
      # NAMES THE SERVICE, IN THE MAKER'S WORDS — AND NO LONGER ITS ENV VAR (onboarding,
      # 2026-10-13). "Not configured" was the old label this method exists to replace, and an addon
      # with two sidecars makes it ambiguous in exactly the way that label was, so the sentence
      # still says WHICH service is missing. What it stopped saying is "(set BOXES_SIDECAR_URL)":
      # the card is read by the maker, who cannot set anything, and the variable belongs to the
      # person running the server. For them it is `Maker::Addons::Services.env_key_for(missing)` —
      # `<NAME>_SIDECAR_URL`, so BOXES_SIDECAR_URL for boxes — and it is named on the Help page's
      # "For the person running this server" section and in docs/INSTALL.md, never on the card.
      # Maker::Addons::Services still owns the derivation the lookup below uses.
      #
      # ORDER IS min_host FIRST, and it matters only for an addon that is BOTH too new and
      # unconfigured. The host level is the more fundamental answer: on a host that cannot run the
      # addon at all, sending an operator to set a sidecar URL is advice that will not help.
      #
      # STILL ONLY COSMETIC, exactly as the min_host arm is. `Tools::AddonsController` does not gate
      # on `available?` (see states_key_permitted?'s note below) — a greyed addon stays reachable by
      # URL, where its page shows this reason in place of the bundle. This makes the gallery and the
      # page honest; it is not an access control, and reading it as one is how a real gate ends up
      # not being written.
      def unavailable_reason
        # IN THE MAKER'S WORDS, NUMBERS AFTER (UX audit H, 2026-11-02): "host" and "level" are this
        # API's vocabulary, not the reader's, so the sentence names the product and the levels follow
        # in parentheses for whoever reports it.
        if min_host > Maker::Addons::Host::LEVEL
          return "Needs a newer Tinkerex than this server runs (level #{min_host}; this server is " \
                 "level #{Maker::Addons::Host::LEVEL})"
        end

        missing = services.find { |name| Maker::Addons::Services.url_for(name).blank? }
        return if missing.nil?

        "Needs the #{missing} service, which this server doesn't run"
      end

      # DOES THIS MANIFEST SAY IT WANTS `name`? Read by Tools::AddonFilesController#show, the one
      # endpoint gated on a declaration.
      #
      # WHAT THAT GATE IS, IN THE WORDS spec §8.1 INSISTS ON: DECLARATION CONSISTENCY, NOT
      # CONTAINMENT. A Ring 1 bundle is browser code running same-origin in the signed-in session,
      # so it can call ANY /tools/<key>/… endpoint the user can — including another addon's, whose
      # manifest may well declare `library:read`. Nothing here stops that and nothing is claimed to.
      # What it buys is that an addon which quietly starts reading the library has to SAY SO in the
      # manifest the operator reads at publish time, in a deployment where publishing a bundle IS
      # the deploy and there is no review step in between. The real boundary on that endpoint is the
      # `current_user` scope in the controller, one layer down, and that one is load-bearing.
      #
      # Compares the NAME only. `reasoning` is prose for the operator's card; a check that also
      # required it would refuse an addon over a documentation defect.
      def declares_permission?(name) = permissions.any? { |p| p["name"].to_s == name.to_s }
    end

    module Registry
      module_function

      API_VERSION = "1"
      CACHE_KEY = "maker/addons/manifests"
      TTL = 5.minutes
      REQUIRED = %w[key title icon description api_version entry].freeze
      # KEYS A BUILT-IN TOOL ALREADY ANSWERS TO (Maker::ToolPins::BUILT_IN). `material` has its own
      # page at /tools/material, routed above `tools/:key`, so an addon keyed it would be unreachable
      # with nothing to say why; `calculator` is the built-in calculator's pin key, so pinning an
      # addon keyed it would pin the calculator. Refused like every problem: skipped and reported.
      RESERVED_KEYS = Maker::ToolPins::BUILT_IN.keys.freeze

      # Sorted by [title, key]: sort_by is not stable, and source order must never be user-visible.
      #
      # THE states_key CHECK NEEDS THE WHOLE INDEX, WHICH IS WHY IT IS HERE AND NOT IN `build`.
      # `build` is handed one manifest and cannot see whether the addon being claimed agreed — the
      # question is about a PAIR of manifests, so it is asked where both are in scope.
      def all
        index = manifests
        # ONE warn per problem, per call — the cadence the states_key warn always had (see
        # states_key_permitted?'s note). Before problems existed, a manifest `build` refused was
        # skipped with NO log line at all, so a typo'd manifest left an operator nothing to find.
        problems(index).each { |p| Rails.logger.warn("addon #{p[:key].inspect}: #{p[:reason]}") }
        index.filter_map { |m| build(m) }
             .select { |addon| states_key_permitted?(addon, index) }
             .sort_by { |a| [ a.title, a.key ] }
      end

      def find(key) = all.find { |a| a.key == key.to_s }

      # WHY `build` WOULD REFUSE THIS MANIFEST, OR nil. The ONE definition of those refusals:
      # `build` asks it first, and `problems` — read by `addons:check` and the local /tools notice —
      # reports it, so an author learns why a tool never appeared instead of finding nothing.
      # Production behaviour is unchanged: a manifest with a problem is still SKIPPED, never raised
      # on (§14c — one bad addon must never take /tools down).
      def problem_with(manifest)
        return "not a JSON object" unless manifest.is_a?(Hash)

        missing = REQUIRED.reject { |k| manifest[k].present? }
        return "missing #{missing.join(', ')}" if missing.any?
        key = manifest["key"].to_s
        return "key #{key.inspect} is reserved for a built-in tool" if RESERVED_KEYS.include?(key)
        unless manifest["api_version"].to_s == API_VERSION
          return "api_version #{manifest['api_version'].to_s.inspect} — this host speaks #{API_VERSION.inspect}"
        end

        nil
      end

      # THE WHOLE-INDEX REPORT, `[{key:, reason:}]` in index order. Every manifest `build` refuses,
      # plus the two problems only a whole index can show:
      #
      #   - an unreciprocated states_key — `states_key_permitted?` DECIDES; this only reports it.
      #   - a DUPLICATE key among the addons `all` serves — REPORTED, NOT SKIPPED. `find` answers
      #     whichever sorts first by [title, key]; changing what production serves is not this
      #     method's business. A skipped manifest sharing a served one's key is reported as skipped,
      #     not as a duplicate, because only one of the two is actually reachable.
      #
      # A keyless entry is named by its position, counting from 1 ("entry 3"), so it can be found.
      # Handed no index, it reads `manifests` — so an unreachable source reports [] exactly as `all`
      # serves [].
      def problems(index = manifests)
        served = index.filter_map { |m| build(m) }.select { |addon| states_key_permitted?(addon, index) }
        counts = served.map(&:key).tally
        reported = Set.new

        index.each_with_index.filter_map do |manifest, position|
          reason = problem_with(manifest)
          if reason.nil?
            addon = build(manifest)
            if !states_key_permitted?(addon, index)
              reason = "claims states_key #{addon.states_key.inspect}, which does not name it back in shares_states_with"
            elsif counts[addon.key] > 1 && reported.add?(addon.key)
              reason = "duplicate key — #{counts[addon.key]} entries share it and only one is reachable"
            end
          end
          { key: problem_key(manifest, position), reason: } if reason
        end
      end

      def problem_key(manifest, position)
        manifest.is_a?(Hash) && manifest["key"].present? ? manifest["key"].to_s : "entry #{position + 1}"
      end

      # A fetch failure returns [] for THIS request and caches nothing — rescuing outside
      # `Rails.cache.fetch` is deliberate. Rescuing inside would cache the empty result, so a
      # two-second blip would grey every addon out for the whole TTL.
      #
      # WHETHER TO CACHE AT ALL IS THE SOURCE'S OWN ANSWER (`Source#cacheable?`), never a class
      # check here — the same predicate the two asset paths already honour
      # (Tools::AddonsController's `expires_in` and `#cached_asset`). It was consulted for assets
      # and NOT for this index, so on a dev box — where `Source::Local` answers false — an addon
      # author's bundle BYTES updated instantly while the manifest describing them stayed up to
      # five minutes stale. That is worse than uniform staleness: the half that updates is the half
      # that makes you believe the other half did. Production is unchanged, because the HTTP source
      # answers true; a self-hoster baking `public/addons` into the image (production.rb defaults
      # ADDON_SOURCE_PATH when ADDON_SOURCE_URL is blank) trades the cache for one `Pathname#read`
      # + `JSON.parse` per call — microseconds, and exactly the trade `Local#cacheable?` declares.
      #
      # `Source.current` is resolved ONCE and reused inside the block: it ALLOCATES a source per
      # call, and this method now asks it two questions.
      def manifests
        source = Source.current
        return source.manifests unless source.cacheable?

        Rails.cache.fetch(CACHE_KEY, expires_in: TTL) { source.manifests }
      rescue StandardError => e
        Rails.logger.warn("addon source unavailable: #{e.class}: #{e.message}")
        []
      end

      def build(manifest)
        return if problem_with(manifest)

        Addon.new(
          key: manifest["key"].to_s, title: manifest["title"].to_s, icon: manifest["icon"].to_s,
          description: manifest["description"].to_s, entry: manifest["entry"].to_s,
          pins: manifest["pins"].is_a?(Hash) ? manifest["pins"] : {},
          services: manifest["services"].is_a?(Array) ? manifest["services"].map(&:to_s) : [],
          # Only "wide" is meaningful today. Anything else — absent, nil, a typo, a value a NEWER
          # addon invents for a host version we haven't shipped yet — collapses to the same default
          # as "absent" rather than erroring: a manifest is fetched from a source this process does
          # not control (Maker::Addons::Source), so an unrecognized value must degrade, not 500.
          layout: manifest["layout"].to_s == "wide" ? "wide" : nil,
          # The addon_key an addon's saved Maker::AddonState rows live under — read AND written
          # under this key (Tools::AddonStatesController#index / Tools::AddonsController#create). Defaults to the addon's own
          # `key`, exactly as pins/services/layout default, so every existing addon is unaffected.
          #
          # THIS IS A DELIBERATE TRUST WIDENING, AND IT NOW HAS A HOST-SIDE CONSTRAINT. A manifest
          # that declares `states_key: "other-addon"` asks for both read AND write access to
          # "other-addon"'s saved states — for every user — which is real power, not a naming
          # convenience, so it is worth knowing why an addon can ask for it at all: the field exists
          # for a successor addon (e.g. "boxes-next") to keep reading and writing a predecessor's
          # saved states under its own key. The grant is no longer unconditional: `Registry.all`'s
          # `states_key_permitted?` refuses the claim unless "other-addon" names this addon back in
          # its own `shares_states_with` — including when "other-addon" does not exist in the index
          # at all (audit §2.1). It was safe with no constraint only because the trust model was
          # "just me / trusted forks," and manifests are fetched from a private repo we control
          # (Maker::Addons::Source) — an addon we didn't write could not appear in the list to begin
          # with. That is exactly why it was cheap to make the constraint real now, before that trust
          # model ever needs to widen to third-party sources or manifests we don't author ourselves.
          states_key: manifest["states_key"].presence || manifest["key"].to_s,
          # ALL OPTIONAL, ALL DEGRADING — the rule `layout` already follows. A manifest comes from a
          # source this process does not control.
          version: manifest["version"].presence&.to_s,
          author: manifest["author"].presence&.to_s,
          license: manifest["license"].presence&.to_s,
          homepage: manifest["homepage"].presence&.to_s,
          # Kept as an array of hashes rather than a richer object: the only consumers are a view and
          # an operator reading a card. An entry without a `name` is dropped rather than coerced —
          # coercion would invent a `reasoning` the author never wrote.
          permissions: Array(manifest["permissions"]).select { |p| p.is_a?(Hash) && p["name"].present? },
          # AN INTEGER OR NOTHING. `"2".to_i` is 2, which would silently honour a string a JSON
          # manifest should not contain; refusing it leaves the addon available, which is the
          # failure direction an operator can actually diagnose.
          min_host: manifest["min_host"].is_a?(Integer) ? manifest["min_host"] : 0,
          # `Array()` means a BARE STRING is accepted here as a one-element list, unlike `services`
          # and `pins` which type-check. Lenient in the CONSENT direction — the worst case is an
          # author writing `"shares_states_with": "boxes-next"` and it working — so it is safe, but
          # it is leniency rather than validation and the doc says "array of strings".
          shares_states_with: Array(manifest["shares_states_with"]).map(&:to_s),
          # PER-SERVICE READ TIMEOUTS, `{service_name => seconds}`. Filtered to POSITIVE INTEGERS,
          # entry by entry, for `min_host`'s reason one line up and one more of its own:
          #
          #   - `"60"` (the string) is REFUSED rather than coerced. `.to_i` would honour a value a
          #     JSON manifest should not contain, and the failure direction that leaves — the
          #     service keeps the 30 s default — is the one an operator can diagnose, because it is
          #     simply today's behaviour rather than a novel one.
          #   - 0 and negatives are refused because Net::HTTP reads `read_timeout: 0` as "give up
          #     immediately", so the obvious typo would take a working sidecar down completely
          #     rather than degrade.
          #
          # PER ENTRY, NOT PER HASH: one malformed value must not discard the sibling entries that
          # are fine — an addon with two sidecars should not lose the good timeout to the bad one.
          # THE CAP IS NOT APPLIED HERE. This records WHAT THE MANIFEST ASKED FOR; the host's
          # ceiling is Maker::Addons::ServiceProxy.read_timeout_for, at the point of use, so an
          # operator changing ADDON_SERVICE_MAX_TIMEOUT does not need the 5-minute manifest cache
          # to expire before it takes effect.
          service_timeouts: (manifest["service_timeouts"].is_a?(Hash) ? manifest["service_timeouts"] : {})
            .select { |_name, seconds| seconds.is_a?(Integer) && seconds.positive? }
            .transform_keys(&:to_s),
          # THE EXTENSIONS THIS TOOL CAN OPEN (host level 4) — what the file page's "Open in <tool>"
          # frame matches against `File.extname(name).downcase`. Normalised by `opens_partition`
          # below, ONE reading shared with Maker::Addons::Check; an entry that is not an extension is
          # DROPPED here, silently, and reported there, so a typo costs the author one entry and never
          # the tool, and what the author is told about is exactly what production serves.
          opens: opens_partition(manifest["opens"]).first,
          # THE GALLERY'S SECTION (host level 4): one of CATEGORIES, exactly spelled, or nil for
          # anything else including absent — `layout`'s rule, for `layout`'s reason. COSMETIC:
          # `Tools::HomeController` groups the gallery by it and keeps inspectors and references out of
          # the New menu, and nothing gates on it.
          category: CATEGORIES.include?(manifest["category"]) ? manifest["category"] : nil
        )
      end

      CATEGORIES = %w[generate inspect reference].freeze

      # ONE EXTENSION: an optional leading dot and then letters and digits — nothing a filename's
      # `File.extname` could never answer. Case-folded afterwards, so `/i` is about what is accepted.
      EXTENSION = /\A\.?[a-z0-9]+\z/i

      # THE ONE READING OF `opens`: `[kept, dropped]`. Anything but an Array keeps nothing and drops
      # nothing (there is no entry to report); each String is stripped, the leading dot made present,
      # the case folded; every other entry — a non-String, a blank, `"g code"`, `".."` — is dropped.
      # `build` takes the first half; Maker::Addons::Check reports the second, entry by entry with its
      # spelling, so the author's report cannot drift from the rule the host serves by.
      def opens_partition(raw)
        return [ [], [] ] unless raw.is_a?(Array)

        kept, dropped = raw.partition { |entry| entry.is_a?(String) && entry.strip.match?(EXTENSION) }
        [ kept.map { |entry| ".#{entry.strip.delete_prefix('.').downcase}" }, dropped ]
      end

      # MUTUAL DECLARATION, OR NO SHARING. The claimant names the target in `states_key`; the target
      # must name the claimant in `shares_states_with`. Anything else is refused, INCLUDING a claim
      # on an addon that is not in the index at all — see the test for why the permissive reading is
      # the dangerous one.
      #
      # THE TARGET MUST ALSO BUILD, NOT MERELY APPEAR IN THE RAW INDEX. Finding the entry by key is
      # not enough: an entry `build` itself REJECTS — missing a REQUIRED key, or declaring an
      # api_version this host doesn't speak — would otherwise CONFER a grant on its own behalf while
      # never appearing in `Registry.all`. `Registry.problems` names such an entry as skipped, but no
      # surface shows what it would have GRANTED, so an operator could never audit it. `build` is
      # pure and reads only the one manifest handed to it, so calling it again here costs nothing
      # and introduces no ordering dependency on `index`.
      #
      # WHAT THIS DOES *NOT* CLOSE, STATED PLAINLY BECAUSE AN EARLIER DRAFT OF THIS COMMENT CLAIMED
      # OTHERWISE AND WAS FALSE. There are TWO ways a target can be invisible in the gallery, and
      # this clause closes ONE: `build` rejecting it. The other is the target being skipped by THIS
      # SAME CHECK, and such a target still confers a grant. Probed, against the exact index the old
      # comment offered as its example (A claims B, B reciprocates A, B claims C unreciprocated, C
      # malformed): **A IS ADMITTED with states_key "b" while B is absent from `Registry.all`** — so
      # the "transitively too" claim was simply not true of the code. It is also HARMLESS, which is
      # why the check is not made recursive: that target still had to write `shares_states_with`
      # itself, so no addon ever receives a namespace whose owner did not consent. Consent is the
      # property that matters here; gallery visibility is not.
      #
      # SKIP, NOT GREY OUT — DELIBERATELY THE OPPOSITE OF `min_host`'S CHOICE ABOVE, and the two do
      # not generalise to each other. `min_host` leaves a too-new addon LISTED with an
      # `unavailable_reason`, on the grounds that an addon which silently never appears reads as a
      # broken deploy. That argument does not reach here, because no action in
      # `Tools::AddonsController` gates on `available?` at all. Every reader of it is cosmetic: the
      # gallery card (`app/views/tools/home/index.html.erb`), the addon page, which draws the reason
      # instead of mounting the bundle (`app/views/tools/addons/show.html.erb`), the New menu's list
      # and the pin door's refusal. A listed-but-unavailable addon is still `Registry.find`-able,
      # `load_addon` still succeeds, and the states list and `#create` still serve `@addon.states_key` exactly
      # as if nothing were wrong. Greying this out would leave the hole wide open while LOOKING
      # closed. A future editor harmonising the two decisions is the mistake to watch for — don't.
      #
      # A refusal SKIPS the addon, exactly as an unsupported api_version does, rather than raising:
      # one bad manifest must never take /tools down. THE SKIP IS NO LONGER SILENT, AND THIS METHOD
      # ONLY DECIDES. `Registry.problems` REPORTS the refusal — read by `bin/rails addons:check` and
      # the /tools notice in local environments — and `all` LOGS it, one warn per problem per call.
      # Do not put a log line back here: `all` and `problems` both call this method, so a warn here
      # would repeat the one `all` already writes, several times over. That warn fires ONCE PER
      # `Registry.all`, i.e. once per request, NOT once per deploy: only `manifests` is cached, and
      # `.all` re-filters the cached index on every call — which is every `/tools` render and every
      # `Registry.find` through `load_addon`. Measured: 5 calls, 5 lines, with the index cached.
      # Left as-is deliberately (deduplicating it means process-global state for a log line), but a
      # standing unreciprocated claim in production is one warn per request until the manifest is
      # fixed, and that is a log-volume fact worth knowing before reading it as a loop.
      #
      # A↔B CYCLES ARE ADMITTED, NOT A BUG. Two addons each naming the other in both `states_key` AND
      # `shares_states_with` are both admitted, and their saved-state namespaces SWAP rather than one
      # inheriting the other. It cannot loop — this method reads the raw TARGET HASH directly and
      # never calls itself (or `states_key_permitted?`) on the target — and it requires both manifest
      # authors to deliberately opt in. Nothing downstream keys a foreign key, a route, or an
      # authorization decision on `addon_key`; the one cosmetic consequence is
      # `Tools::AddonParamsController#show` falling back to `state.addon_key` for a download filename
      # when the state's own name parameterizes to blank.
      def states_key_permitted?(addon, index)
        return true if addon.states_key == addon.key

        target = index.find { |m| m.is_a?(Hash) && m["key"].to_s == addon.states_key }
        !!(target && build(target) && Array(target["shares_states_with"]).map(&:to_s).include?(addon.key))
      end
    end
  end
end
