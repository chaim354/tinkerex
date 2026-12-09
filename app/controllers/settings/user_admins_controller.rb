module Settings
  class UserAdminsController < ApplicationController
    include Settings::ManagesAccounts

    before_action :set_user

    # PATCH /settings/users/:id/set_admin {admin: "1"|"0"}: the state asked for, not a toggle, so a
    # double submit is harmless. The demo account is refused rather than flagged -- the flag would be
    # ignored (User#can_manage_accounts?), and a page reading "admin" over it would mislead.
    # `update_column`, not `update!`: a flag flip must not fail on an unrelated validation of an old row.
    def update
      admin = params[:admin] == "1"
      if admin && Tinkerex::Demo.demo?(@user)
        return redirect_to edit_settings_user_path(@user), status: :see_other,
                           alert: "#{@user.email} is the shared demo account and cannot be an admin."
      end

      @user.update_column(:admin, admin)
      redirect_to edit_settings_user_path(@user), status: :see_other,
                  notice: admin ? "#{@user.email} is now an admin." : "#{@user.email} is no longer an admin."
    end
  end
end
