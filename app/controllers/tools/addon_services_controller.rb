module Tools
  # GET and POST /tools/:key/service/:service/*path: the same-origin proxy to a sidecar the addon's
  # manifest declares. The params-wrapping rule this depends on lives in AddonDoor.
  class AddonServicesController < BaseController
    include AddonDoor

    def show = proxy

    def create = proxy

    private

    # Three refusals, each 404: a service the manifest does not name, one the host has no URL for,
    # and a traversing path. The URL comes only from ENV, never from the addon, which is what keeps
    # this from being an SSRF primitive.
    def proxy
      url = sidecar_url_for(params[:service])
      return head(:not_found) if url.nil?

      path = Addons::Source.new(url).asset_path!(params[:path])
      # `request.get?` is false for a HEAD routed to #show, so HEAD is checked too, or it would be
      # forwarded as a POST (Brakeman's VerbConfusion check).
      get_like = request.get? || request.head?
      res = Addons::ServiceProxy.current.call(
        method: get_like ? :get : :post, url: url, path: path,
        params: get_like ? request.query_parameters : request.request_parameters,
        # The manifest asks; the host decides. The clamp lives in read_timeout_for, beside its
        # default and cap, so no call site can apply the cap differently or not at all.
        read_timeout: Addons::ServiceProxy.read_timeout_for(
          @addon.service_timeouts[params[:service].to_s]
        )
      )
      type, disposition = proxied_delivery(res.content_type)
      send_data res.body, type:, disposition:, status: res.status
    rescue Addons::Source::Error, Addons::ServiceProxy::Error
      head :not_found
    end

    # The manifest must declare the service and the host must have a URL for it; both, so an
    # undeclared service never falls back to a guess. The declaration check is the per-addon SSRF
    # guard and stays here; where a service lives is deployment-wide and lives in Addons::Services.
    def sidecar_url_for(name)
      return nil unless @addon.services.include?(name.to_s)

      Addons::Services.url_for(name)
    end

    # What a sidecar may be served as under this app's origin. Echoing the sidecar's type inline is a
    # same-origin script-execution channel: a GET to a POST-only endpoint returns an HTML 405 page,
    # and a sidecar's output is derived from user input.
    #
    # The list is what the sidecars actually emit, minus what is unsafe inline:
    #   application/json  generator lists and error bodies. The boxes bundle reads an error message
    #                     only when the type includes "json"; demoting it degrades every error.
    #   image/jpeg        generator sample photos; gallery.js sets `img.src` at this proxy, so they
    #                     must stay inline.
    #   text/plain        openscad's catalog reads.
    #   model/*           openscad's rendered 3MF.
    #
    # image/svg+xml is deliberately absent: SVG is script-capable and `nosniff` does not help. The
    # box generator still works because preview.js fetches the text and builds its own data: URL. To
    # serve SVG into an `<img src>`, add it with a `Content-Security-Policy: sandbox` header, never by
    # relaxing this list.
    #
    # Anything unlisted is an opaque download, not a refusal: a 415 would turn a sidecar upgrade into
    # an outage, while octet-stream + attachment is inert and still reaches a `fetch()` caller.
    PROXIED_INLINE_TYPES = %w[application/json image/jpeg image/png text/plain].freeze
    PROXIED_INLINE_TYPE_PREFIXES = %w[model/].freeze

    # -> [type, disposition]. Parameters (`; charset=utf-8`) are stripped and not echoed: the
    # allowlist decides the whole header.
    def proxied_delivery(content_type)
      base = content_type.to_s.split(";").first.to_s.strip.downcase
      inline = PROXIED_INLINE_TYPES.include?(base) ||
               PROXIED_INLINE_TYPE_PREFIXES.any? { |prefix| base.start_with?(prefix) }
      inline ? [ base, "inline" ] : [ "application/octet-stream", "attachment" ]
    end
  end
end
