module V1
  # WHAT THE TWO DEVICE-ENROLMENT DOORS SHARE — V1::Devices::LoginsController#create (email +
  # password) and V1::DevicesController#create (an already-authenticated device adding a sibling).
  #
  # DELIBERATELY NOT capability-gated, and it is the one non-gate on this API that has to be
  # argued rather than assumed -- "a share deployment has no devices to sync" is true and is
  # the wrong reading. A Device is not only a sync participant: its token is the ONLY
  # credential the whole v1 API accepts (see Authentication), including /v1/maker/*. Gating
  # enrollment on `syncable` would make a share deployment's API unauthenticatable, taking the
  # maker layer -- the entire product in that mode -- down with it, at the login endpoint,
  # where nobody would look for it.
  #
  # `syncable` IS READ BELOW, AND IT IS STILL NOT A GATE: every deployment enrols a device; a
  # syncable one also hands it a sync grant, and the others answer `sync: null` (D1, 2026-10-13).
  module DeviceEnrolment
    extend ActiveSupport::Concern

    # THE SHARED DEMO ACCOUNT ENROLS NO DEVICE (Tinkerex::Demo). A device token is a credential to the
    # whole v1 API that outlives the visitor's browser session until the nightly reset destroys the
    # row, and on a syncable deployment enrolling brokers a sync grant onto a library every visitor
    # shares. Refused on both doors BEFORE anything is brokered or minted -- and, at login, before the
    # password is even checked, so a stranger learns nothing about the demo's password here. 403
    # with its own code rather than the generic 401: the demo address is public, so naming it hides
    # nothing, and a client can tell the visitor why. Pinned by device_login_test.rb.
    DEMO_REFUSAL = { error: "demo_account" }.freeze

    included do
      # A GRANT THAT CANNOT BE BROKERED ANSWERS 503 AND MINTS NO MAKER DEVICE -- the sync server
      # unreachable, erroring, or rejecting a credential, all FileLayer::FetchError (SyncGrant#call).
      # Both actions broker the grant BEFORE Device.register!, so the raise lands first: a device
      # holding a maker token and no way to sync must sign in again anyway, and a clear retry beats a
      # half-enrolled device. The body names no cause -- the message can carry the sync server's
      # internal address -- so the cause goes to the log. Pinned by
      # test/integration/v1/device_login_test.rb.
      rescue_from FileLayer::FetchError, with: :sync_unavailable
    end

    private

    # WHICH LIBRARY THIS DEPLOYMENT KEEPS -- so the desktop app can tell a maker on share or s3 that
    # there is nothing for it to sync, rather than mounting nothing. Asked of the adapter actually
    # SERVING, never re-read from ENV; the names are the LIBRARY_BACKEND values FileLayer.build
    # selects each adapter by, and test/integration/v1/device_login_test.rb holds every leg to the
    # value it was launched with.
    def library_info
      adapter = FileLayer.current
      backend = case adapter
      when FileLayer::Share then "share"
      when FileLayer::S3 then "s3"
      when FileLayer::ChunkRemote then "chunk_remote"
      end
      { backend:, syncable: adapter.capabilities.syncable? }
    end

    # nil where there is nothing to sync; otherwise a fresh grant per enrolment, never cached
    # (FileLayer::ChunkRemote::SyncGrant -- chunk_remote is the one syncable backend, and its sync
    # server is the separate process a device is pointed at).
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
