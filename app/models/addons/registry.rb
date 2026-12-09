module Addons
  # Addons are declared by manifests fetched from the addon source (Addons::Source), not listed
  # here, so an addon ships without editing this repo and republishing a bundle is the deploy.
  #
  # An addon that builds but cannot run here (`min_host`, an unconfigured service) greys out via
  # `available?`. A manifest that does not build at all (malformed, an api_version we do not speak)
  # is skipped instead, and `Registry.problems` says why. Either way, one bad addon must never take
  # /tools down.
  Addon = Data.define(:key, :title, :icon, :description, :entry, :pins, :services, :layout,
                      :states_key, :version, :author, :license, :homepage, :permissions,
                      :min_host, :shares_states_with, :service_timeouts, :opens, :category) do
    # False when the addon builds but cannot run here, e.g. it asks for a newer host.
    def available? = unavailable_reason.nil?

    # A reason, not a boolean, so a too-new addon does not send an operator to check env vars.
    #
    # Two arms. A declared service with no URL here must grey the card out; otherwise the bundle
    # mounts and its first `host.service.*` call 404s.
    #
    # The sentence names the missing service in the maker's words, never its env var: the maker
    # cannot set anything. The variable (`Addons::Services.env_key_for`) is named for the operator
    # on the Help page and in docs/INSTALL.md.
    #
    # min_host first: on a host that cannot run the addon, a sidecar URL will not help.
    #
    # Cosmetic only: `Tools::AddonsController` does not gate on `available?` (see
    # states_key_permitted?), so a greyed addon stays reachable by URL, where its page shows this
    # reason instead of the bundle. It is not an access control.
    def unavailable_reason
      # In the maker's words, numbers after: "host" and "level" are this API's vocabulary.
      if min_host > Addons::Host::LEVEL
        return "Needs a newer Tinkerex than this server runs (level #{min_host}; this server is " \
               "level #{Addons::Host::LEVEL})"
      end

      missing = services.find { |name| Addons::Services.url_for(name).blank? }
      return if missing.nil?

      "Needs the #{missing} service, which this server doesn't run"
    end

    # Does this manifest say it wants `name`? Read by Tools::AddonFilesController#show.
    #
    # Declaration consistency, not containment. A bundle runs same-origin in the signed-in session
    # and can call any /tools/<key>/… endpoint the user can, including another addon's. What this
    # buys is that an addon which starts reading the library has to say so in the manifest the
    # operator reads at publish time. The real boundary is the `current_user` scope in the
    # controller.
    #
    # Compares the name only: requiring `reasoning` would refuse an addon over a documentation
    # defect.
    def declares_permission?(name) = permissions.any? { |p| p["name"].to_s == name.to_s }
  end

  module Registry
    module_function

    API_VERSION = "1"
    CACHE_KEY = "maker/addons/manifests"
    TTL = 5.minutes
    REQUIRED = %w[key title icon description api_version entry].freeze
    # Keys a built-in tool already answers to (ToolPins::BUILT_IN): an addon keyed `material` would
    # be shadowed by the built-in page's route, and one keyed `calculator` would pin the
    # calculator. Refused like every problem: skipped and reported.
    RESERVED_KEYS = ToolPins::BUILT_IN.keys.freeze

    # Sorted by [title, key]: sort_by is not stable, and source order must never be user-visible.
    #
    # The states_key check needs the whole index (it is about a pair of manifests), which is why it
    # is here and not in `build`.
    def all
      index = manifests
      # One warn per problem per call, so a refused manifest always leaves the operator a log line.
      problems(index).each { |p| Rails.logger.warn("addon #{p[:key].inspect}: #{p[:reason]}") }
      index.filter_map { |m| build(m) }
           .select { |addon| states_key_permitted?(addon, index) }
           .sort_by { |a| [ a.title, a.key ] }
    end

    def find(key) = all.find { |a| a.key == key.to_s }

    # Why `build` would refuse this manifest, or nil: the one definition of those refusals. `build`
    # asks it first and `problems` reports it, so an author learns why a tool never appeared. A
    # manifest with a problem is skipped, never raised on (§14c).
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

    # The whole-index report, `[{key:, reason:}]` in index order: every manifest `build` refuses,
    # plus the two problems only a whole index can show:
    #
    #   - an unreciprocated states_key (`states_key_permitted?` decides; this only reports).
    #   - a duplicate key among the addons `all` serves: reported, not skipped, because changing
    #     what production serves is not this method's business. A skipped manifest sharing a
    #     served one's key is reported as skipped, since only one of the two is reachable.
    #
    # A keyless entry is named by its position from 1 ("entry 3"). With no index it reads
    # `manifests`, so an unreachable source reports [] exactly as `all` serves [].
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

    # A fetch failure returns [] for this request and caches nothing; rescuing outside
    # `Rails.cache.fetch` is deliberate, or a two-second blip would grey every addon out for the
    # whole TTL.
    #
    # Whether to cache at all is the source's own answer (`Source#cacheable?`), the same predicate
    # the asset paths honour, so a dev author's manifest and bundle bytes stay equally fresh.
    #
    # `Source.current` allocates a source per call, so it is resolved once.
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
        # Only "wide" is meaningful. Anything else (absent, a typo, a value a newer addon invents)
        # collapses to the default rather than erroring: a manifest comes from a source this process
        # does not control, so an unrecognized value must degrade, not 500.
        layout: manifest["layout"].to_s == "wide" ? "wide" : nil,
        # The addon_key this addon's saved AddonState rows are read and written under. Defaults to
        # the addon's own `key`.
        #
        # A deliberate trust widening: `states_key: "other-addon"` asks for read and write access
        # to other-addon's saved states for every user. It exists so a successor addon can keep a
        # predecessor's states. `states_key_permitted?` refuses the claim unless other-addon names
        # this addon back in `shares_states_with`, including when other-addon is not in the index.
        states_key: manifest["states_key"].presence || manifest["key"].to_s,
        # All optional, all degrading, as `layout`: a manifest comes from a source this process
        # does not control.
        version: manifest["version"].presence&.to_s,
        author: manifest["author"].presence&.to_s,
        license: manifest["license"].presence&.to_s,
        homepage: manifest["homepage"].presence&.to_s,
        # An entry without a `name` is dropped rather than coerced; coercion would invent a
        # `reasoning` the author never wrote.
        permissions: Array(manifest["permissions"]).select { |p| p.is_a?(Hash) && p["name"].present? },
        # An integer or nothing. A string is refused rather than coerced, leaving the addon
        # available, which is the failure an operator can diagnose.
        min_host: manifest["min_host"].is_a?(Integer) ? manifest["min_host"] : 0,
        # `Array()` accepts a bare string as a one-element list, unlike `services` and `pins`.
        # Lenient in the consent direction only, so it is safe.
        shares_states_with: Array(manifest["shares_states_with"]).map(&:to_s),
        # Per-service read timeouts, `{service_name => seconds}`, filtered entry by entry to
        # positive integers: a string is refused rather than coerced (as `min_host`), and 0 or a
        # negative would make Net::HTTP give up immediately. Per entry, so one bad value does not
        # discard the good ones. The cap is not applied here: Addons::ServiceProxy.read_timeout_for
        # applies it at use, so a change to ADDON_SERVICE_MAX_TIMEOUT does not wait for the
        # manifest cache.
        service_timeouts: (manifest["service_timeouts"].is_a?(Hash) ? manifest["service_timeouts"] : {})
          .select { |_name, seconds| seconds.is_a?(Integer) && seconds.positive? }
          .transform_keys(&:to_s),
        # The extensions this tool can open (host level 4), matched against
        # `File.extname(name).downcase`. A non-extension entry is dropped here silently and
        # reported by Addons::Check, so a typo costs the author one entry, never the tool.
        opens: opens_partition(manifest["opens"]).first,
        # The gallery's section (host level 4): one of CATEGORIES exactly, or nil, `layout`'s rule.
        # Cosmetic: nothing gates on it.
        category: CATEGORIES.include?(manifest["category"]) ? manifest["category"] : nil
      )
    end

    CATEGORIES = %w[generate inspect reference].freeze

    # One extension: an optional leading dot, then letters and digits. Case-folded afterwards.
    EXTENSION = /\A\.?[a-z0-9]+\z/i

    # The one reading of `opens`: `[kept, dropped]`. Anything but an Array keeps and drops nothing;
    # each String is stripped, given a leading dot and case-folded; every other entry (a
    # non-String, a blank, `"g code"`, `".."`) is dropped. `build` takes the first half and
    # Addons::Check reports the second, so the author's report cannot drift from what is served.
    def opens_partition(raw)
      return [ [], [] ] unless raw.is_a?(Array)

      kept, dropped = raw.partition { |entry| entry.is_a?(String) && entry.strip.match?(EXTENSION) }
      [ kept.map { |entry| ".#{entry.strip.delete_prefix('.').downcase}" }, dropped ]
    end

    # Mutual declaration, or no sharing. The claimant names the target in `states_key`; the target
    # must name the claimant in `shares_states_with`. Anything else is refused, including a claim on
    # an addon that is not in the index at all (the permissive reading is the dangerous one).
    #
    # The target must also build, not merely appear in the raw index: an entry `build` rejects
    # would otherwise confer a grant while never appearing in `Registry.all`, where no operator
    # could audit it. `build` is pure, so calling it again costs nothing.
    #
    # Not recursive, on purpose: a target that this same check skips still confers a grant. That is
    # harmless, because the target still wrote `shares_states_with` itself; consent is what matters,
    # not gallery visibility.
    #
    # Skip, not grey out, deliberately unlike `min_host`. Nothing in `Tools::AddonsController` gates
    # on `available?` (every reader is cosmetic), so a greyed addon would still read and write the
    # claimed states: the hole would stay open while looking closed. Do not harmonise the two.
    #
    # This method only decides. `problems` reports the refusal and `all` logs it; do not add a log
    # line here, since both call this. `all`'s warn fires once per `Registry.all` call (per request),
    # because only `manifests` is cached.
    #
    # A↔B cycles are admitted: both authors opted in, their namespaces swap, and it cannot loop
    # because this reads the target's raw hash and never recurses. Nothing keys authorization on
    # `addon_key`.
    def states_key_permitted?(addon, index)
      return true if addon.states_key == addon.key

      target = index.find { |m| m.is_a?(Hash) && m["key"].to_s == addon.states_key }
      !!(target && build(target) && Array(target["shares_states_with"]).map(&:to_s).include?(addon.key))
    end
  end
end
