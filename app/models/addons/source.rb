require "net/http"
require "json"
require "pathname"

module Addons
  # Fetches the addon index and assets from the configured source: over HTTP (`ADDON_SOURCE_URL`,
  # the separate addons container; production always) or off local disk (`ADDON_SOURCE_PATH`,
  # dev/test; see `Local`). `configured?` gates availability; `stub` is the test seam.
  #
  # The source is a dumb static host, and its location comes only from env: a manifest-supplied
  # URL would be an SSRF primitive pointed at the internal network.
  class Source
    class Error < StandardError; end

    READ_TIMEOUT = 5
    OPEN_TIMEOUT = 2

    class << self
      attr_writer :stub

      def configured? = ENV["ADDON_SOURCE_URL"].present? || ENV["ADDON_SOURCE_PATH"].present?
      def base_url = ENV.fetch("ADDON_SOURCE_URL")

      # ADDON_SOURCE_PATH wins if both are set, so a stray ADDON_SOURCE_URL can never make a
      # dev/test run hit the network by surprise.
      def current
        @stub || (ENV["ADDON_SOURCE_PATH"].present? ? Local.new(ENV.fetch("ADDON_SOURCE_PATH")) : new(base_url))
      end

      def reset! = @stub = nil

      # One guard shared by Source and Local, so the two cannot drift. `path` comes off the URL, so
      # it is rejected, never normalized: expand_path would turn "a/../../b" into a valid path and
      # fetch the wrong file (as FileLayer::S3#key_for, §14a). A NUL is refused because Pathname
      # raises ArgumentError on one.
      def validate_asset_path!(path)
        p = path.to_s
        raise Error, "empty asset path" if p.empty?
        raise Error, "absolute asset path refused: #{p.inspect}" if p.start_with?("/")
        raise Error, "NUL byte refused: #{p.inspect}" if p.include?("\0")
        raise Error, "traversal refused: #{p.inspect}" if p.split("/").any? { |seg| seg == ".." || seg == "." || seg.empty? }

        p
      end
    end

    def initialize(base_url) = @base = base_url.to_s.chomp("/")

    # The index: an Array of manifest Hashes. Anything else is a malformed source.
    def manifests
      parsed = JSON.parse(get("/manifests.json"))
      raise Error, "manifests.json must be an array, got #{parsed.class}" unless parsed.is_a?(Array)

      parsed
    rescue JSON::ParserError => e
      raise Error, "malformed manifests.json: #{e.message}"
    end

    # Raw bytes for one addon asset.
    def asset(key, path) = get("/#{key}/#{asset_path!(path)}")

    def asset_path!(path) = self.class.validate_asset_path!(path)

    # May this source's output (the index and its assets) be cached? A predicate the source
    # answers, rather than a class check at the call site. The index asks it too
    # (`Registry#manifests`): caching only the assets would pair fresh bundle bytes with a stale
    # manifest, which is worse than uniform staleness.
    #
    # True over HTTP, where every asset is a fresh connection and a full-body buffer, per module per
    # page view. False on Local (below).
    def cacheable? = true

    private

    def get(path)
      uri = URI.parse("#{@base}#{path}")
      res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                            open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT) do |http|
        http.get(uri.request_uri)
      end
      raise Error, "#{path} -> HTTP #{res.code}" unless res.is_a?(Net::HTTPSuccess)

      res.body
    # Every failure must become Source::Error, or Registry's degrade-to-no-addons rescue misses it
    # and the page 500s. That includes SSLError for an HTTPS source, and URI::Error: a path that
    # passes validate_asset_path! may still hold spaces, newlines or non-ASCII, which make
    # `URI.parse` raise. Only HTTP mode reaches this; Local never parses a URI, so tests on Local
    # cannot cover it.
    rescue URI::Error, SystemCallError, Net::OpenTimeout, Net::ReadTimeout, SocketError,
           OpenSSL::SSL::SSLError => e
      raise Error, "#{path} -> #{e.class}: #{e.message}"
    end

    # Local-filesystem mode, selected by ADDON_SOURCE_PATH, for dev/test only.
    #
    # Pointing ADDON_SOURCE_URL back at this same Rails process makes every asset fetch a
    # synchronous nested request into the Puma pool the outer request already occupies: reentrancy
    # that stalls and 404s asset requests (CLAUDE.md §14e). Reading off disk avoids it; a bigger
    # thread count would not scale with an addon's dependencies.
    #
    # In a development `bin/rails server`, the reloader's per-request overhead can still make the
    # stock 3 threads drop concurrent asset fetches; run with `RAILS_MAX_THREADS=16`. Production
    # and test are unaffected.
    class Local
      def initialize(root) = @root = Pathname.new(root.to_s)

      def manifests
        parsed = JSON.parse(read("manifests.json"))
        raise Error, "manifests.json must be an array, got #{parsed.class}" unless parsed.is_a?(Array)

        parsed
      rescue JSON::ParserError => e
        raise Error, "malformed manifests.json: #{e.message}"
      end

      def asset(key, path) = read("#{key}/#{Source.validate_asset_path!(path)}")

      # Never: the read is free, and a cached copy would hide an addon author's edit for the TTL.
      def cacheable? = false

      private

      def read(relative_path)
        @root.join(relative_path).read
      rescue Errno::ENOENT, Errno::EISDIR, Errno::ENOTDIR, Errno::EACCES => e
        raise Error, "#{relative_path} -> #{e.class}: #{e.message}"
      end
    end
  end
end
