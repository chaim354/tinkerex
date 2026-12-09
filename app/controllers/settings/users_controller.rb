# Accounts, for an admin: list every account, add one confirmed with a password the admin types, and
# manage each other account. The browser twin of the console tasks in lib/tasks/tinkerex.rake.
#
# Its subject is every account on the server, not current_user's rows, which is why lookups are
# User.find and the admin gate comes first. A non-admin, and the shared demo whatever its row says
# (User#can_manage_accounts?), is sent back to Settings.
#
# Never the signed-in account: your own password and deletion live on the Account page, behind your
# current password. That also keeps an admin on the server: the one acting always remains one, so
# nothing here can remove the last.
module Settings
  class UsersController < ApplicationController
    include Settings::ManagesAccounts

    before_action :set_user, only: %i[edit destroy]

    def index
      @users = User.order(:id).to_a
      @new_user = User.new
    end

    # POST /settings/users {user: {email, password, admin}}. Confirmed on the spot: the admin chose
    # this person, and a self-hosted server usually has no mail to confirm by.
    def create
      @new_user = User.new(new_user_params.merge(confirmed_at: Time.current, admin: params.dig(:user, :admin) == "1",
                                                 onboarding_pending: true))
      if password_given?(@new_user, new_user_params[:password]) && @new_user.save
        # On share and s3 each account scans its own catalog of the one library, so without this the
        # new account opens an empty library until the next sweep. The folder is already confirmed:
        # this page sits behind require_library_folder!.
        Library::ScanJob.enqueue_for(@new_user) if capabilities.scannable?
        redirect_to settings_users_path, status: :see_other,
                    notice: "Added #{@new_user.email}. Give them the password you set."
      else
        @users = User.order(:id).to_a
        render :index, status: :unprocessable_entity
      end
    end

    def edit; end

    # DELETE /settings/users/:id {confirm_email}. The account's whole cascade (kept complete by
    # tenant_cleanup_test.rb), so the admin types its address first. Library files are not part of it.
    def destroy
      unless params[:confirm_email].to_s.strip.downcase == @user.email
        @confirm_error = "Type #{@user.email} exactly to delete this account."
        return render :edit, status: :unprocessable_entity
      end

      @user.destroy!
      redirect_to settings_users_path, status: :see_other, notice: "Deleted #{@user.email}."
    end

    private

    # `admin` is read on its own in #create, never permitted: a role key in a permit list is what
    # Brakeman's PermitAttributes check catches, and `== "1"` states what the checkbox sends.
    def new_user_params = params.require(:user).permit(:email, :password)
  end
end
