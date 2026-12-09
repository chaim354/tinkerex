# frozen_string_literal: true

module FileLayer
  class ChunkRemote
    # The sync grant a device receives when it signs in to the maker app (§8). The desktop app signs
    # in here and syncs against the sync server, which has no password login, so this app brokers:
    # with the user's bootstrap token (users.sync_device_token, from Provisioning) it mints a sibling
    # device for the signing-in machine, then reads head_seq back with the new token, which also
    # proves the server accepts it. A token the server refuses never leaves this class.
    #
    # Nothing is cached (§14a's transport rule): each call builds transports from the tokens it is
    # handed, so one instance cannot carry one user's credential into another's request.
    #
    # Two addresses on purpose: this app dials CHUNK_REMOTE_URL (an internal alias); the grant hands
    # out SYNC_PUBLIC_URL, where devices reach the same server. It is read first, so a deployment
    # that cannot name the devices' door mints nothing on the sync server.
    #
    # `provisioning:` and `transport_for:` (a token -> transport builder) are injectable for tests.
    class SyncGrant
      def initialize(provisioning: Provisioning.new, transport_for: nil)
        @provisioning = provisioning
        @transport_for = transport_for ||
                         ->(token) { Transport.new(base_url: ENV.fetch("CHUNK_REMOTE_URL"), token:) }
      end

      # -> { url:, device_token:, user_id:, device_id:, head_seq: }; the ids and the cursor are the
      # sync server's. Raises FetchError when the server is unreachable, errors, or rejects a
      # credential, or when Provisioning fails. A 2xx missing a field is a contract violation and
      # raises KeyError, loudly.
      def call(user, device_name:)
        url = ENV.fetch("SYNC_PUBLIC_URL")
        bootstrap = @provisioning.call(user)
        token = @transport_for.call(bootstrap).post("/v1/devices", { name: device_name }).fetch("device_token")
        who = @transport_for.call(token).get("/v1/devices/whoami")

        { url:, device_token: token, user_id: who.fetch("user_id"), device_id: who.fetch("device_id"),
          head_seq: who.fetch("head_seq") }
      end
    end
  end
end
