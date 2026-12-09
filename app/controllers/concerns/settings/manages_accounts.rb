module Settings
  # The admin gate and the account lookup, shared by Settings::UsersController and the doors on an
  # account's own page. The gate comes first in every one of them.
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

    # A blank password is refused here, not left to validation: User#password_required? is false when
    # there is no password and no digest (the single sign-on seam), so a blank one would create an
    # account nobody can sign in to, or reset one to nothing, and report success. True when the
    # password may go on to validation.
    def password_given?(user, password)
      return true if password.to_s.present?

      user.errors.add(:password, :blank)
      false
    end
  end
end
