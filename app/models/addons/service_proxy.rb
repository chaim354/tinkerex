require "net/http"
require "json"

module Addons
  # Proxies one request from an addon bundle to a sidecar the addon's manifest declares. Has
  # Source's `.stub=`/`current`/`reset!` seam, so a test injects a fake instead of stubbing
  # Net::HTTP globally (this suite has no `Object#stub`).
  #
  # This class does not decide which service or URL to use; Addons::Services and the controller
  # enforce the manifest-vs-ENV split. By the time a call reaches here, the URL is trusted.
  class ServiceProxy
    class Error < StandardError; end

    # status: Integer HTTP status; content_type: String (may be nil if the sidecar omitted one);
    # body: String (raw bytes).
    Response = Data.define(:status, :content_type, :body)

    # The read timeout a service gets when its manifest asks for nothing.
    READ_TIMEOUT = 30
    OPEN_TIMEOUT = 5

    # The host's ceiling on what a manifest may ask for. A manifest comes from a source this process
    # does not control (§14c), so how long it may hold a thread cannot be the author's decision
    # alone; but some sidecars legitimately need more than 30 s (OpenSCAD caps its own render at 60).
    #
    # The proxy is synchronous and holds a Puma thread for the whole round trip. With 16 threads on
    # one worker, sixteen renders at the cap occupy every thread for two minutes, health check
    # included. So the cap bounds worst-case head-of-line blocking; it is not a performance knob,
    # and a bigger number is no substitute for an async job.
    MAX_TIMEOUT_DEFAULT = 120

    class << self
      attr_writer :stub

      def current = @stub || new
      def reset! = @stub = nil

      # The operator's ceiling, read per call so a test that sets it is seen.
      #
      # `Integer(…, exception: false)` rather than `.to_i`, which answers 0 for "abc" and would
      # clamp every service to an instant timeout on one typo. A missing, unparseable or
      # non-positive value falls back to the default, failing toward "works".
      def max_read_timeout
        parsed = Integer(ENV["ADDON_SERVICE_MAX_TIMEOUT"].to_s, exception: false)
        parsed&.positive? ? parsed : MAX_TIMEOUT_DEFAULT
      end

      # -> the read timeout to actually use, given whatever the manifest asked for (nil if it
      # asked for nothing). A request above the cap gets the cap, not an error: the manifest is
      # versioned independently of this host, and refusing it would take a working addon down on
      # a deploy that merely lowered the ceiling (Registry's "degrade, never raise").
      def read_timeout_for(requested)
        return READ_TIMEOUT unless requested.is_a?(Integer) && requested.positive?

        [ requested, max_read_timeout ].min
      end
    end

    # Bounds a sidecar's response so a misbehaving sidecar cannot exhaust Rails' memory: the
    # controller hands the body to `send_data`, which buffers it whole. Enforced while streaming,
    # not after a full buffer, because the point is to cap memory.
    MAX_BODY_BYTES = 20_000_000

    # url: the sidecar's base, already trusted. path: already validated by
    # Source.validate_asset_path! upstream; not re-validated here. params: sent as a query string
    # (GET) or a JSON body (POST). Always re-emitted as JSON rather than forwarding the raw body,
    # because sidecars are JSON APIs (Flask's `get_json` refuses a form body) and a GET's params
    # arrive as a query string.
    #
    # read_timeout: seconds, already capped by the caller via `.read_timeout_for`. Only the read
    # timeout is per-service: a sidecar that cannot be connected to within OPEN_TIMEOUT is down
    # however long its renders take.
    def call(method:, url:, path:, params: {}, read_timeout: READ_TIMEOUT)
      uri = URI.parse("#{url.to_s.chomp('/')}/#{path}")
      request = build_request(method, uri, params)

      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                      open_timeout: OPEN_TIMEOUT, read_timeout: read_timeout) do |http|
        http.request(request) do |res|
          body = +""
          res.read_body do |chunk|
            body << chunk
            raise Error, "sidecar response exceeds #{MAX_BODY_BYTES} bytes" if body.bytesize > MAX_BODY_BYTES
          end
          return Response.new(status: res.code.to_i, content_type: res.content_type, body: body)
        end
      end
    # URI::Error because a path that passes validate_asset_path! (which allows spaces, newlines and
    # non-ASCII) can still fail `URI.parse`; as Error the controller maps it to 404, not a 500.
    rescue URI::Error, SystemCallError, Net::OpenTimeout, Net::ReadTimeout, SocketError,
           OpenSSL::SSL::SSLError => e
      raise Error, "#{path} -> #{e.class}: #{e.message}"
    end

    private

    def build_request(method, uri, params)
      case method
      when :get
        uri.query = URI.encode_www_form(params) if params.present?
        Net::HTTP::Get.new(uri)
      when :post
        req = Net::HTTP::Post.new(uri)
        req["Content-Type"] = "application/json"
        req.body = params.to_json
        req
      else
        raise Error, "unsupported method #{method.inspect}"
      end
    end
  end
end
