# frozen_string_literal: true

# Bearer device-token auth for this app's own v1 API.
#
# A second copy of the sync server's device auth (`authenticate` in
# crates/tinkerex-sync/src/auth.rs in chaim354/tinkerex-sync). The duplication is structural: neither
# side can depend on the other, and each owns its own `devices` table (§14j). Nothing checks that the
# two still agree, so if you change device-token verification here, change it there in the same
# breath. The shared steps: strip an optional `Bearer `, trim, refuse a blank token, look the SHA256
# digest up in `devices.token_digest`, stamp `last_seen_at`.
#
# One deliberate difference: only this side expires an idle token (DEVICE_IDLE_DAYS) and revokes
# one. Until the sync server does too, a device's sync token outlives its maker token.
module V1
  module Authentication
    extend ActiveSupport::Concern

    included do
      before_action :authenticate_device!
    end

    private

    def authenticate_device!
      token = request.authorization.to_s.delete_prefix("Bearer ").strip
      @current_device = Device.authenticate(token)
      return render(json: { error: "unauthorized" }, status: :unauthorized) unless @current_device

      @current_user = @current_device.user
      @current_device.touch_seen!
    end

    def current_user = @current_user
    def current_device = @current_device
  end
end
