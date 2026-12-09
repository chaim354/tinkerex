# Your desktop devices and AI assistants. Each row is one holder of a device token; signing one out
# deletes the row, which refuses that token at its next request. An admin does the same for another
# account at Settings::UserDevicesController.
#
# Session-authed, never the device API (§14d): a stolen token must not be able to list the account's
# other devices, sign the real one out, or mint a sibling for itself.
module Settings
  class DevicesController < ApplicationController
    # The name an assistant row gets when the form's field is left blank.
    DEFAULT_ASSISTANT_NAME = "AI assistant".freeze

    # Most recently used first, the order someone looking for a lost laptop reads in.
    # Device#last_active_at is the one definition of the idle clock.
    def index
      @devices = current_user.devices.to_a.sort_by(&:last_active_at).reverse
      @idle_limit = Device.idle_limit
    end

    # POST /settings/devices {device: {name}}: connect an AI assistant. No sync grant: an MCP client
    # never syncs, so a dead sync server must not block it. The token is rendered once on this
    # response, never through a redirect: a flash lives in the session cookie, and the plaintext must
    # not. The demo is refused before anything is minted, as both v1 doors refuse it.
    def create
      if Tinkerex::Demo.demo?(current_user)
        return redirect_to settings_devices_path, status: :see_other,
                           alert: "Refused: the shared demo account cannot connect an assistant."
      end

      name = params.fetch(:device, {}).permit(:name)[:name].to_s.strip.first(80).presence || DEFAULT_ASSISTANT_NAME
      @device = Device.register!(user: current_user, name: name)
      @token = @device.plaintext_token
      @mcp_url = "#{request.base_url}/mcp"
      render :connected
    end

    # Scoped through current_user, never Device.find: a foreign id must 404, not sign out someone
    # else's laptop.
    def destroy
      device = current_user.devices.find(params[:id])
      device.destroy!
      redirect_to settings_devices_path, status: :see_other,
                  notice: "Signed out #{device.name}. It needs your password to sign in again."
    end
  end
end
