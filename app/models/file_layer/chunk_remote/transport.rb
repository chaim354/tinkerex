# frozen_string_literal: true

require "net/http"
require "json"

module FileLayer
  class ChunkRemote
    # The wire for `chunk_remote`: this app talking to a standalone sync server as an ordinary
    # device, over the same v1 API a desktop client uses (CLAUDE.md §6). Every port verb maps to an
    # existing endpoint; if one ever needs a new endpoint, the port has grown a shape the sync
    # protocol does not have, so stop and reconsider rather than adding one.
    #
    # Net::HTTP from stdlib rather than a client gem: §9 keeps dependencies few and permissive.
    class Transport
      OPEN_TIMEOUT = 5
      READ_TIMEOUT = 30

      # The error mapping is the point of this class. As with an unmounted share (§14a), an
      # unreachable sync server must never read as "your file is gone":
      #
      #   timeout / refused / 5xx -> FetchError, retryable (503). The file is fine; the wire is not.
      #   404                     -> NotFound, terminal (404).
      #   409 / 422               -> UnsupportedOperation (422): a clobber, a cycle, a refused name.
      #                              Never succeeds on retry, which is what separates it from
      #                              FetchError.
      #   401 / 403               -> FetchError, retryable on purpose. A rejected device token is an
      #                              operator condition, not a statement about the file; a 404 would
      #                              tell a user their library vanished because a credential lapsed.
      #   501                     -> UnsupportedOperation: the server gated the verb.
      def initialize(base_url:, token:, open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT)
        @base_url = base_url.to_s.chomp("/")
        @token = token
        @open_timeout = open_timeout
        @read_timeout = read_timeout
      end

      def get(path, params = {}) = request(Net::HTTP::Get, path, params:)
      def post(path, body = {}) = request(Net::HTTP::Post, path, body:)
      def delete(path) = request(Net::HTTP::Delete, path)

      private

      def request(klass, path, params: nil, body: nil)
        uri = URI.parse("#{@base_url}#{path}")
        uri.query = URI.encode_www_form(params) if params.present?

        req = klass.new(uri)
        req["Authorization"] = "Bearer #{@token}"
        req["Accept"] = "application/json"
        if body
          req["Content-Type"] = "application/json"
          req.body = body.to_json
        end

        response = perform(uri, req)
        interpret(response, path)
      end

      # Every transport-level failure becomes FetchError here, including the ones Net::HTTP raises.
      # A raw Errno or Timeout would escape the controllers' rescue tables and 500.
      def perform(uri, req)
        Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                                            open_timeout: @open_timeout, read_timeout: @read_timeout) do |http|
          http.request(req)
        end
      rescue Timeout::Error, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ECONNRESET,
             SocketError, OpenSSL::SSL::SSLError, IOError => e
        raise FileLayer::FetchError, "sync server unreachable (#{e.class}): #{e.message}"
      end

      def interpret(response, path)
        code = response.code.to_i
        return parse(response) if code.between?(200, 299)

        body = parse(response)

        # `chunks_missing` arrives as a 422 but must not fall into the generic arm below: that would
        # discard the `missing` hashes the caller needs to upload those chunks and finalize again.
        raise FileLayer::ChunksMissing, Array(body["missing"]) if body["error"] == "chunks_missing"

        message = error_message(response) || "HTTP #{code}"
        case code
        when 404          then raise FileLayer::NotFound, "#{path}: #{message}"
        when 409, 422     then raise FileLayer::UnsupportedOperation, "#{path}: #{message}"
        when 501          then raise FileLayer::UnsupportedOperation, "#{path}: #{message}"
        when 401, 403     then raise FileLayer::FetchError, "sync server rejected this device (#{code}): #{message}"
        else                   raise FileLayer::FetchError, "sync server error #{code} on #{path}: #{message}"
        end
      end

      # A non-JSON body (a proxy's 502 page) is not an error by itself: the status has already been
      # read, so a parse failure must not replace a clear 503 with a JSON::ParserError.
      def parse(response)
        return {} if response.body.blank?

        JSON.parse(response.body)
      rescue JSON::ParserError
        {}
      end

      def error_message(response)
        body = parse(response)
        body["error"].presence || body["errors"]&.first.presence
      end
    end
  end
end
