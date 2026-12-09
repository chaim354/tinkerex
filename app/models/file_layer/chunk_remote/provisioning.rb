# frozen_string_literal: true

module FileLayer
  class ChunkRemote
    # Lazily provisions a remote library for a maker user who has never had one, filling
    # `users.sync_device_token` through the sync server's `POST /v1/admin/libraries` the first time
    # the user touches their library. That per-user token is what keeps two maker users on one
    # deployment out of each other's libraries (§8).
    #
    # Exactly once per user, under concurrency: `user.with_lock` is FOR UPDATE on Postgres and, with
    # this app's immediate transaction mode, SQLite's write lock at BEGIN. A second caller blocks,
    # re-reads the token inside the lock, finds it set, and never dials the admin endpoint.
    #
    # Holding the lock across the admin HTTP call is deliberate: it contends only with another
    # request for the same not-yet-provisioned user, at most once ever, since every later call returns
    # on the fast path before touching the lock.
    #
    # `admin_transport:` is injectable for tests.
    class Provisioning
      def initialize(admin_transport: nil)
        @admin_transport = admin_transport
      end

      # Returns this user's device token, provisioning a library first if needed. Safe to call
      # often: the fast path touches neither the lock nor the network.
      def call(user)
        return user.sync_device_token if user.sync_device_token.present?

        user.with_lock do
          if user.sync_device_token.blank?
            minted = provision_remote!(user)
            # update_column, never update_all: it goes through the attribute type, so `encrypts
            # :sync_device_token` still encrypts the value. update_all writes raw SQL and would store
            # the token in plaintext.
            user.update_column(:sync_device_token, minted)
          end
        end

        user.sync_device_token
      rescue FileLayer::UnsupportedOperation => e
        # The only UnsupportedOperation this call can raise: the admin endpoint refusing because it
        # already has a library for this email (409 email_taken, or a 409/422 from a race). Both mean
        # "claimed remotely, and I did not get a token".
        #
        # Re-raised as FetchError: not NotFound (the library is not gone), and FetchError is what
        # every FileLayer caller already rescues. The message is for whoever reads logs: retrying
        # will not fix it; an operator must issue a device by hand and set users.sync_device_token.
        raise FileLayer::FetchError,
              "cannot auto-provision a library for #{user.email.inspect}: the sync server " \
              "refused (#{e.message}) -- most likely it already has one and this app has no " \
              "local device token for it; automatic retry will not fix this, an operator must " \
              "reissue a device by hand and set users.sync_device_token"
      end

      private

      def provision_remote!(user)
        body = admin_transport.post("/v1/admin/libraries", { email: user.email })
        # .fetch on purpose: a 2xx with no device_token is a contract violation, and writing a nil
        # would look provisioned while leaving the user unable to sync. A loud KeyError, not a 503.
        body.fetch("device_token")
      end

      # Authenticates with SYNC_ADMIN_TOKEN, the operator credential: the admin endpoint accepts
      # nothing else, and no device token can satisfy it. Same server as every per-user request, so
      # CHUNK_REMOTE_URL.
      #
      # Unset is a FetchError, not a KeyError, so an operator who has not configured provisioning
      # sees a named, explained condition rather than a bare stack trace.
      def admin_transport
        @admin_transport ||= Transport.new(
          base_url: ENV.fetch("CHUNK_REMOTE_URL"),
          token: ENV.fetch("SYNC_ADMIN_TOKEN") {
            raise FileLayer::FetchError,
                  "cannot auto-provision a library: SYNC_ADMIN_TOKEN is not set on this " \
                  "deployment -- either set it (matching the sync server's own SYNC_ADMIN_TOKEN) " \
                  "or provision this user's device by hand with `tinkerex-sync device issue` in " \
                  "the sync container and set users.sync_device_token"
          }
        )
      end
    end
  end
end
