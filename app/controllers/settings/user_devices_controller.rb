module Settings
  class UserDevicesController < ApplicationController
    include Settings::ManagesAccounts

    before_action :set_user

    # DELETE /settings/users/:id/devices/:device_id: signs one of this account's desktop devices out
    # (pentest H1b), the admin's twin of Settings::DevicesController#destroy. Found through @user, so
    # a device of any OTHER account 404s, and set_user has already sent the signed-in account to its
    # own pages. Deleting the row is the whole revocation (Device).
    def destroy
      device = @user.devices.find(params[:device_id])
      device.destroy!
      redirect_to edit_settings_user_path(@user), status: :see_other,
                  notice: "Signed #{device.name} out of #{@user.email}."
    end
  end
end
