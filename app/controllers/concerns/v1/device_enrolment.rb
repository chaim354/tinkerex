module V1
  # What the two device-enrolment doors share: login with email and password, and an authenticated
  # device adding a sibling.
  #
  # Not capability-gated, on purpose. A device token is the only credential the whole v1 API accepts
  # (see Authentication), so gating enrolment on `syncable` would make a share deployment's API
  # unauthenticatable (§14a). `syncable` is read below but is not a gate: every deployment enrols a
  # device, and only a syncable one also hands it a sync grant; the others answer `sync: null`.
  module DeviceEnrolment
    extend ActiveSupport::Concern

    # The shared demo account enrols no device (Tinkerex::Demo): a device token outlives the
    # visitor's session, and a sync grant would expose a library every visitor shares. Refused on both
    # doors before anything is minted and, at login, before the password is checked. 403 with its own
    # code: the demo address is public, so naming it hides nothing and the client can say why.
    DEMO_REFUSAL = { error: "demo_account" }.freeze

    included do
      # A grant that cannot be brokered answers 503 and mints no maker device. Both actions broker the
      # grant before Device.register!, so a half-enrolled device (a maker token and no way to sync)
      # never exists. The body names no cause, because the message can carry the sync server's
      # internal address; the cause goes to the log.
      rescue_from FileLayer::FetchError, with: :sync_unavailable
    end

    private

    # Which library this deployment keeps, so the desktop app can tell a share or s3 maker there is
    # nothing to sync. Asked of the adapter actually serving, never re-read from ENV; the names are
    # the LIBRARY_BACKEND values.
    def library_info
      adapter = FileLayer.current
      backend = case adapter
      when FileLayer::Share then "share"
      when FileLayer::S3 then "s3"
      when FileLayer::ChunkRemote then "chunk_remote"
      end
      { backend:, syncable: adapter.capabilities.syncable? }
    end

    # nil where there is nothing to sync; otherwise a fresh grant per enrolment, never cached.
    def sync_grant_for(user, device_name)
      return nil unless FileLayer.current.capabilities.syncable?

      FileLayer::ChunkRemote::SyncGrant.new.call(user, device_name:)
    end

    def sync_unavailable(error)
      Rails.logger.warn("#{self.class.name}##{action_name}: no sync grant: #{error.message}")
      render json: { error: "sync_unavailable" }, status: :service_unavailable
    end
  end
end
