# ACCOUNTS, FOR AN ADMIN (2026-10-21; docs/superpowers/specs/2026-10-21-admin-users-design.md). The
# browser twin of the console doors in lib/tasks/tinkerex.rake: list every account, add one confirmed
# with a password the admin types, and on each other account's page reset its password, make or
# unmake it an admin, sign out one of its desktop devices, or delete it.
#
# EVERY ACCOUNT ON THE SERVER, NOT current_user's OWN ROWS: the controllers whose subject is other
# accounts, which is why their lookups are User.find and the gate comes first. A non-admin -- and the
# shared demo, whatever its row says (User#can_manage_accounts?) -- is sent back to Settings.
#
# NEVER THE SIGNED-IN ACCOUNT. Your password, your address and your deletion are the Account page's,
# behind your current password (Users::RegistrationsController); every member action here sends you
# there. That is also what keeps an admin on the server: the one acting always remains one, so
# demoting or deleting another account can never remove the last. The only door that could is the
# Account page's own delete, which refuses it.
module Settings
  class UsersController < ApplicationController
    include Settings::ManagesAccounts

    before_action :set_user, only: %i[edit destroy]

    def index
      @users = User.order(:id).to_a
      @new_user = User.new
    end

    # POST /settings/users {user: {email, password, admin}}. Confirmed on the spot, as tinkerex:owner
    # does: the admin chose this person, and a self-hosted server usually has no mail to confirm by.
    def create
      @new_user = User.new(new_user_params.merge(confirmed_at: Time.current, admin: params.dig(:user, :admin) == "1",
                                                 onboarding_pending: true))
      if password_given?(@new_user, new_user_params[:password]) && @new_user.save
        # ON A SCANNABLE BACKEND (share, s3) EACH ACCOUNT HOLDS ITS OWN CATALOG OF THE ONE LIBRARY,
        # filled by Library::ScanJob per user, so without this the new account opens an empty library
        # until the next 15-minute sweep. No pending check: this page sits behind
        # require_library_folder!, so the folder is confirmed by construction.
        Library::ScanJob.enqueue_for(@new_user) if capabilities.scannable?
        redirect_to settings_users_path, status: :see_other,
                    notice: "Added #{@new_user.email}. Give them the password you set."
      else
        @users = User.order(:id).to_a
        render :index, status: :unprocessable_entity
      end
    end

    def edit; end

    # DELETE /settings/users/:id {confirm_email}. The account's whole cascade (User's dependent: list,
    # kept complete by test/models/tenant_cleanup_test.rb), so the admin types its address first.
    # Files in the library are not part of it.
    def destroy
      unless params[:confirm_email].to_s.strip.downcase == @user.email
        @confirm_error = "Type #{@user.email} exactly to delete this account."
        return render :edit, status: :unprocessable_entity
      end

      @user.destroy!
      redirect_to settings_users_path, status: :see_other, notice: "Deleted #{@user.email}."
    end

    private

    # `admin` IS READ ON ITS OWN in #create, never permitted here: a role key in a permit list is what
    # Brakeman's PermitAttributes check exists to catch, and `== "1"` says exactly what the checkbox
    # sends rather than leaving the cast to whatever the column accepts.
    def new_user_params = params.require(:user).permit(:email, :password)
  end
end
