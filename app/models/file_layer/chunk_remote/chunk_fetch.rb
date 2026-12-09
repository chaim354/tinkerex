# frozen_string_literal: true

require "net/http"

module FileLayer
  class ChunkRemote
    # Fetches and puts chunk bytes at presigned object-storage URLs. Separate from Transport because
    # it is a different server: no credential of ours (the signature is in the URL) and opaque bytes
    # rather than JSON, so Transport's error mapping would be answering for two servers.
    module ChunkFetch
      OPEN_TIMEOUT = 5
      READ_TIMEOUT = 60

      # Returns bytes, or raises FetchError. A storage failure is retryable (503), never NotFound:
      # the chunk exists, the network did not cooperate (§14a).
      def self.get(url)
        uri = URI.parse(url)
        response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                                                       open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT) do |http|
          http.request(Net::HTTP::Get.new(uri))
        end
        return response.body.to_s.b if response.is_a?(Net::HTTPSuccess)

        # A 404 from storage is not a 404 from the sync server: the server presigned this chunk, so
        # storage disagreeing is an inconsistency, not a deleted file.
        raise FileLayer::FetchError, "chunk storage answered #{response.code} for a presigned URL"
      rescue Timeout::Error, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ECONNRESET,
             SocketError, OpenSSL::SSL::SSLError, IOError => e
        raise FileLayer::FetchError, "chunk storage unreachable (#{e.class}): #{e.message}"
      end

      # Puts one chunk's bytes (ChunkRemote#put_chunk). Raises FetchError on anything short of
      # success, never NotFound: a rejected PUT (expired signature, full disk) says nothing about
      # whether the file exists. Content-Type is generic on purpose: bytes are routed, not inspected.
      def self.put(url, bytes)
        uri = URI.parse(url)
        req = Net::HTTP::Put.new(uri)
        req["Content-Type"] = "application/octet-stream"
        req.body = bytes
        response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                                                       open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT) do |http|
          http.request(req)
        end
        return if response.is_a?(Net::HTTPSuccess)

        raise FileLayer::FetchError, "chunk storage answered #{response.code} for a presigned PUT"
      rescue Timeout::Error, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ECONNRESET,
             SocketError, OpenSSL::SSL::SSLError, IOError => e
        raise FileLayer::FetchError, "chunk storage unreachable (#{e.class}): #{e.message}"
      end
    end
  end
end
