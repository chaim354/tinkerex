module Settings
  # THE ADMIN GATE AND THE ACCOUNT LOOKUP, shared by Settings::UsersController and the three doors on
  # an account's own page (Settings::UserPasswordsController, Settings::UserAdminsController,
  # Settings::UserDevicesController). The gate comes first in every one of them.
  module ManagesAccounts
    extend ActiveSupport::Concern

    included do
      before_action :require_account_manager!
    end

    private

    def require_account_manager!
      return if current_user.can_manage_accounts?

      redirect_to settings_path, alert: "Only an admin can manage users.", status: :see_other
    end

    def set_user
      @user = User.find(params[:id])
      return unless @user == current_user

      redirect_to edit_user_registration_path, status: :see_other,
                  alert: "Your own account is changed here, behind your current password."
    end

    # A BLANK PASSWORD IS REFUSED HERE, NOT LEFT TO DEVISE: User#password_required? answers false when
    # there is neither a password nor a digest (the single sign-on seam), so a blank one would make a
    # new account nobody can sign in to, or "reset" a passwordless account to nothing, and report
    # success either way. True when the password may go on to validation.
    def password_given?(user, password)
      return true if password.to_s.present?

      user.errors.add(:password, :blank)
      false
    end
  end
end
