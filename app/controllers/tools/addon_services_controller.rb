module Tools
  # GET and POST /tools/:key/service/:service/*path — the same-origin proxy to a sidecar the addon's
  # manifest declares. One route per verb, both into #proxy; the params-wrapping rule that is
  # load-bearing here lives in AddonDoor.
  class AddonServicesController < BaseController
    include AddonDoor

    def show = proxy

    def create = proxy

    private

    # Proxy one request to a sidecar the addon's manifest declares. THREE refusals, each 404:
    # a service the manifest does not name, a service the host has no URL for, and a traversing path.
    # The URL never comes from the addon — only from ENV — which is what keeps this from being an
    # SSRF primitive (spec §4.1).
    def proxy
      url = sidecar_url_for(params[:service])
      return head(:not_found) if url.nil?

      path = Maker::Addons::Source.new(url).asset_path!(params[:path])
      # `request.get?` is false for a HEAD request even though the GET route routes HEAD to #show
      # like any other GET route does by default — Brakeman's VerbConfusion
      # check catches exactly this shape. `head?` is checked alongside it so a HEAD request is
      # forwarded (and its params read) the same way a GET is, not silently treated as a POST.
      get_like = request.get? || request.head?
      res = Maker::Addons::ServiceProxy.current.call(
        method: get_like ? :get : :post, url: url, path: path,
        params: get_like ? request.query_parameters : request.request_parameters,
        # THE MANIFEST ASKS; THE HOST DECIDES. Resolution lives in ServiceProxy.read_timeout_for
        # rather than here, next to the default and the cap it clamps against, so a second call
        # site cannot ship with the cap applied differently — or not at all.
        read_timeout: Maker::Addons::ServiceProxy.read_timeout_for(
          @addon.service_timeouts[params[:service].to_s]
        )
      )
      type, disposition = proxied_delivery(res.content_type)
      send_data res.body, type:, disposition:, status: res.status
    rescue Maker::Addons::Source::Error, Maker::Addons::ServiceProxy::Error
      head :not_found
    end

    # The manifest must DECLARE the service, and the host must have a URL for it. Both, not either —
    # an addon naming a service the host never configured must not fall back to a guess.
    #
    # THE DECLARATION CHECK STAYS HERE; ONLY THE ENV LOOKUP MOVED. The two halves answer different
    # questions and only one of them is per-request: "did THIS addon's manifest declare this
    # service" is about `@addon`, and it is the spec §4.1 SSRF guard — without it any addon could
    # name any service the deployment configures. "Where does that service live" is deployment-wide,
    # and `Addon#unavailable_reason` now asks it too in order to grey an unconfigured addon out, so
    # the derivation lives once in Maker::Addons::Services rather than being spelled here and there.
    def sidecar_url_for(name)
      return nil unless @addon.services.include?(name.to_s)

      Maker::Addons::Services.url_for(name)
    end

    # WHAT A SIDECAR MAY BE SERVED AS, UNDER THIS APP'S OWN ORIGIN. The proxy used to echo
    # `res.content_type` verbatim with `disposition: "inline"`, which is a same-origin script-
    # execution channel wearing a proxy's clothes — and NOT a hypothetical one: the path is
    # routed for GET and POST while the boxes sidecar's `/generate` is POST-only, so a plain GET to it
    # reaches Werkzeug's 405 page, `Content-Type: text/html`, rendered inline as OUR document. The
    # bodies a sidecar emits are static today so there is no working XSS, but the channel is open
    # and the first sidecar endpoint that reflects any input closes the gap for an attacker, not us.
    # Its sibling Tools::AddonAssetsController has always mapped through `content_type_for`; this is
    # that same rule,
    # arriving late on the more dangerous of the two doors (a sidecar's output is DERIVED FROM USER
    # INPUT; an addon's own asset is a static file the operator published).
    #
    # THE LIST IS THE UNION OF WHAT THE SIDECARS ACTUALLY EMIT, minus what is unsafe inline —
    # verified against sidecar/boxes/app.py and sidecar/openscad/app.py, not guessed:
    #   application/json  boxes' generator lists + its JSON error bodies. LOAD-BEARING: the boxes
    #                     bundle's preview.js branches on `content-type` including "json" to read
    #                     an error message, so demoting this would silently degrade every sidecar
    #                     error to the generic fallback text.
    #   image/jpeg        the `/sample/<name>` generator photos. ALSO LOAD-BEARING: gallery.js sets
    #                     `img.src` straight at this proxy, so these must stay INLINE or the tiles
    #                     stop rendering.
    #   text/plain        openscad's catalog reads.
    #   model/*           openscad's rendered 3MF (`model/3mf`).
    #
    # image/svg+xml IS DELIBERATELY ABSENT, and that is the one entry worth explaining because it
    # is the box generator's main output. SVG is script-capable and `nosniff` does not help, so it
    # must not be a same-origin inline document. It costs nothing here: preview.js consumes the
    # render with `fetch()` + `res.text()` and re-encodes it into a `data:image/svg+xml` URL
    # itself, and neither Content-Type nor Content-Disposition affects a fetch() body. So the
    # generator keeps working byte-for-byte while the top-level-navigation path stops being a
    # script vector. If a future bundle wants an SVG straight in an `<img src>`, add it back
    # WITH a `Content-Security-Policy: sandbox` response header, not by relaxing this line.
    #
    # Anything unlisted is served as an opaque download rather than refused: a proxy that 415s on
    # an unexpected type turns a sidecar upgrade into an outage, while octet-stream + attachment
    # is inert in every browser and still delivers the bytes to a `fetch()` caller.
    PROXIED_INLINE_TYPES = %w[application/json image/jpeg image/png text/plain].freeze
    PROXIED_INLINE_TYPE_PREFIXES = %w[model/].freeze

    # -> [type, disposition]. Parameters (`; charset=utf-8`, which Flask appends to text/*) are
    # stripped before matching and not echoed back — the allowlist decides the whole header.
    def proxied_delivery(content_type)
      base = content_type.to_s.split(";").first.to_s.strip.downcase
      inline = PROXIED_INLINE_TYPES.include?(base) ||
               PROXIED_INLINE_TYPE_PREFIXES.any? { |prefix| base.start_with?(prefix) }
      inline ? [ base, "inline" ] : [ "application/octet-stream", "attachment" ]
    end
  end
end
