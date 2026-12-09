module Tools
  # GET /tools/:key/asset/*path: an addon's bundle and its pinned modules, proxied same-origin.
  class AddonAssetsController < BaseController
    include AddonDoor

    # This skip is not a no-op, and its one real effect is the point. The CSRF token check it
    # removes never runs for a GET anyway. What it disables is `verify_same_origin_request`: that
    # after_action stays installed, but only `verify_authenticity_token` marks a request for it, so
    # skipping the before_action switches it off. Do not "restore" the before_action thinking the
    # skip is inert.
    #
    # The guard must go, not be narrowed: it fires on any non-XHR JavaScript response, which is
    # exactly what the browser's own `<script type="module">` and ESM `import` loads look like. It
    # exists to stop a third-party `<script src>` reading a per-user secret out of the body, and
    # every addon asset is the same static bundle for every viewer.
    #
    # Residual: the door is still behind `authenticate_user!`, but a third-party page can
    # `<script src>` an addon path and see 200 vs 404 via onload/onerror, without reading the body.
    # That makes it a login-state oracle and, per key, an addon-inventory oracle. Small (no bytes
    # leak, no state changes) but real; closing it (content-hash URLs, another auth shape) is a
    # product decision.
    skip_forgery_protection only: :show

    # Same-origin is not a convenience: the addon source and sidecars are internal-only, so a browser
    # cannot reach them, and CSP is script_src :self. Proxying lets the addon's JS run with the
    # host's session and no token.
    def show
      source = Addons::Source.current
      body = cached_asset(source, @addon.key, params[:path])
      # A repeat navigation inside the window costs no request at all. `public: false` because this
      # sits behind authenticate_user! and a shared cache must not hold a session-fetched response.
      expires_in ASSET_TTL, public: false if source.cacheable?
      send_data body, type: content_type_for(params[:path]), disposition: "inline"
    rescue Addons::Source::Error
      head :not_found
    end

    private

    # The addon index is already cached for Registry::TTL, so a republished bundle already takes that
    # long to be noticed. Matching it adds no staleness the system did not have: the index and the
    # assets it names expire together. Immutable content-hash URLs would need a per-publish version
    # in the manifest, which the manifest contract does not have.
    ASSET_TTL = Addons::Registry::TTL

    # Bodies above this are served but not cached. Bundle assets are small JS/CSS/JSON, and Solid
    # Cache shares the app's database, so an outlier is cheaper refused than discovered as a cache
    # table full of one file.
    MAX_CACHED_ASSET_BYTES = 8_000_000

    # The rescue sits outside the cache write (as in Registry#all): a Source::Error must propagate to
    # #show's 404, never be cached, or a two-second accessory blip becomes a broken addon page for
    # the whole TTL.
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

    # `path` reaches this key before Source.validate_asset_path! runs, so it is scoped under a fixed
    # namespace and never used to address anything but the cache.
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
