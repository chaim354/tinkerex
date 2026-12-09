module Settings
  class UserPasswordsController < ApplicationController
    include Settings::ManagesAccounts

    before_action :set_user

    # PATCH /settings/users/:id/reset_password {user: {password}}. Also confirms the account and
    # clears a lock left from before 2026-10-22, when failed attempts still locked accounts. Devise
    # keeps the password's salt in the session, so the account's other browser sessions end, and the
    # new password signs out its desktop devices too (User#revoke_devices_after_password_change),
    # which the page says.
    #
    # A REFUSED RESET PUTS THE ROW BACK BEFORE THE PAGE RE-RENDERS (found in review): the unlock and
    # the confirmation are assigned in memory before Devise validates the password, so without the
    # restore the page reported "unlocked" over an account the database still holds locked.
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
