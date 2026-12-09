module Settings
  class UserPasswordsController < ApplicationController
    include Settings::ManagesAccounts

    before_action :set_user

    # PATCH /settings/users/:id/reset_password {user: {password}}. Also confirms the account and
    # clears any old lock. The new password ends the account's other browser sessions and signs out
    # its desktop devices (User#revoke_devices_after_password_change).
    #
    # A refused reset restores the row before re-rendering: the unlock and confirmation were assigned
    # in memory, and the page would otherwise report a state the database does not hold.
    def update
      password = params.require(:user)[:password].to_s
      @user.assign_attributes(password:, locked_at: nil, failed_attempts: 0, unlock_token: nil)
      @user.confirmed_at ||= Time.current
      if password_given?(@user, password) && @user.save
        redirect_to edit_settings_user_path(@user), status: :see_other, notice: "Set a new password for #{@user.email}."
      else
        @user.restore_attributes(%i[locked_at failed_attempts unlock_token confirmed_at])
        render "settings/users/edit", status: :unprocessable_entity
      end
    end
  end
end
