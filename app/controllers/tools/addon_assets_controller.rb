module Tools
  # GET /tools/:key/asset/*path — an addon's bundle and its pinned modules, proxied same-origin.
  class AddonAssetsController < BaseController
    include AddonDoor

    # `skip_forgery_protection` only does `skip_before_action :verify_authenticity_token`
    # (actionpack's request_forgery_protection.rb, `protect_from_forgery`) — it does NOT skip the
    # `verify_same_origin_request` after_action, which stays installed via
    # `append_after_action :verify_same_origin_request` and runs on every request regardless. This
    # is not a no-op: `verify_authenticity_token` is the ONLY place that calls
    # `mark_for_same_origin_verification!`, and the after_action's first condition is
    # `marked_for_same_origin_verification?`. Skip the before_action and the request is never
    # marked, so the after_action's guard short-circuits to nothing. If a future reader sees the
    # after_action still `append`ed and "restores" the before_action believing the skip was inert,
    # they undo this fix.
    #
    # Scoped to exactly one effect, because the asset route is GET-only: `verified_request?` is
    # already
    # true for every GET (`verify_authenticity_token` treats GET/HEAD as "should be safe and
    # idempotent" and never checks a token for them), so the CSRF-token check this skip removes
    # was doing nothing here regardless. The ONLY thing this skip actually disables is the
    # cross-origin-JS guard (`verify_same_origin_request`) that piggybacks on the same
    # before_action having run. That guard exists to stop a third-party page's
    # `<script src="our-host/...">` from having ITS origin execute OUR JS with the visiting
    # user's cookies attached, letting the attacker's page read a *per-user secret* the response
    # body would otherwise leak (the classic script-inclusion/JSONP-era attack the check was built
    # for). It does not apply here: every addon asset is the same static bundle for every viewer —
    # there is no per-user data in the body to exfiltrate. And it must be disabled, not narrowed:
    # `verify_same_origin_request` fires unconditionally for any non-XHR JS response regardless of
    # Origin, which is exactly what the browser's own `<script type="module" src="...">`/ESM
    # `import` load looks like (same-origin, plain GET, non-XHR) — the guard has no way to tell
    # that load apart from a hostile one, so it must go for the endpoint's one real caller to work
    # at all.
    #
    # Residual, stated plainly: the asset door still sits behind `authenticate_user!` (ApplicationController — F-44 moved it there; this file no longer declares it),
    # so this is not made anonymous. But a signed-in user's browser will run ANY page's embedded
    # `<script src>` with that user's session cookie attached, same-origin check or not — that is
    # what this skip removes. A third-party page can still `<script src>` a chosen addon key/path
    # and observe success (200 vs 404) via `onload`/`onerror`, without reading the response body.
    # That makes this endpoint a login-state oracle ("is this visitor signed in to our app?") and,
    # per addon key, an addon-inventory oracle ("does this signed-in user's server have addon X
    # configured?"). Small — no response bytes leak, no state changes — but real, and a reader
    # should not have to rediscover it. Whether that residual is acceptable, or the endpoint
    # should move to a per-manifest content hash / different auth shape to close it, is a product
    # decision, not one made by this comment.
    skip_forgery_protection only: :show

    # Same-origin proxy for the addon's bundle and its pinned modules. Same-origin is not a
    # convenience: the addon source and the sidecars are internal-only (no `port:` in deploy.yml), so
    # a browser cannot reach them, and CSP is script_src :self (spec §4.2). Proxying is what lets the
    # addon's JS run with the host's session and no token (spec §3.3).
    #
    # CACHED NOW, BOUNDED BY THE REGISTRY'S OWN TTL — see ASSET_TTL.
    def show
      source = Maker::Addons::Source.current
      body = cached_asset(source, @addon.key, params[:path])
      # A repeat navigation inside the window then costs NOTHING — no request at all, which is the
      # larger half of the win: a page load fetches 4–6 modules at once and that burst landed on the
      # web pool every single time. `public: false` because this endpoint sits behind
      # authenticate_user! and a shared cache must not hold a response fetched with a session.
      expires_in ASSET_TTL, public: false if source.cacheable?
      send_data body, type: content_type_for(params[:path]), disposition: "inline"
    rescue Maker::Addons::Source::Error
      head :not_found
    end

    private

    # HOW STALE AN ASSET MAY BE, AND WHY THAT NUMBER. The old comment on the asset action said
    # caching was
    # deferred because "a stale bundle reads as 'my fix didn't deploy', which is worse than a slow
    # one", and it was right about the risk and wrong about the baseline: the addon INDEX is already
    # cached for Registry::TTL, so a republished bundle already takes up to five minutes to be
    # noticed at all. Matching that number means caching adds NO staleness the system did not
    # already have — the index and the assets it names now expire together, instead of assets being
    # fresh against an index that is not.
    #
    # NOT THE CONTENT-HASH SCHEME the audit ultimately wants (immutable URLs, cached for a year).
    # That needs a per-publish version to key on, and the manifest contract has none — Registry
    # REQUIREs key/title/icon/description/api_version/entry and nothing that changes when only an
    # asset's bytes do. Adding one is a change to the manifest format, which lives in a separate
    # repo and would have to be rolled out to every bundle; it belongs with the addon API plan, not
    # here. This is the version of the fix that is entirely inside this repo's control.
    ASSET_TTL = Maker::Addons::Registry::TTL

    # Bodies above this are served but NOT cached. A bundle asset is JS/CSS/JSON — the largest in
    # production is makerjs at ~180 KB — so anything at this scale is anomalous, and Solid Cache
    # writes to the same Postgres/SQLite the sync engine uses. Refusing to cache the outlier is
    # cheaper than discovering it as a cache table full of one file.
    MAX_CACHED_ASSET_BYTES = 8_000_000

    # THE RESCUE SITS OUTSIDE THE CACHE WRITE, and that placement is the same one Registry#all
    # documents: a Source::Error must propagate to #show's rescue (-> 404) rather than being
    # cached. Caching a failure would turn a two-second accessory blip into five minutes of a
    # broken addon page — the exact bug Registry's comment was written about, one layer down.
    def cached_asset(source, key, path)
      return source.asset(key, path) unless source.cacheable?

      cached = Rails.cache.read(asset_cache_key(key, path))
      return cached if cached

      body = source.asset(key, path)
      if body.bytesize <= MAX_CACHED_ASSET_BYTES
        Rails.cache.write(asset_cache_key(key, path), body, expires_in: ASSET_TTL)
      end
      body
    end

    # `path` is already validated by Source.validate_asset_path! before it reaches the source, but
    # it is interpolated into a cache key here BEFORE that validation runs — so it is scoped under a
    # fixed namespace and never used to address anything but the cache.
    def asset_cache_key(key, path) = [ "maker/addons/asset", key, path.to_s ]

    def content_type_for(path)
      case File.extname(path.to_s)
      when ".js"   then "text/javascript"
      when ".css"  then "text/css"
      when ".json" then "application/json"
      when ".svg"  then "image/svg+xml"
      else "application/octet-stream"
      end
    end
  end
end
