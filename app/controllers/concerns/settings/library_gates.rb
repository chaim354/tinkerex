module Settings
  # The two gates in front of changing the library folder, shared by Settings::LibraryController
  # (#update) and Settings::LibraryChildrenController (#index, the change form's chooser).
  module LibraryGates
    extend ActiveSupport::Concern

    private

    def require_share!
      return if Tinkerex::LibraryRoot.share?

      message = "This library has no folder to choose."
      respond_to do |format|
        format.json { render json: { error: message }, status: :not_found }
        format.html { redirect_to settings_library_path, alert: message, status: :see_other }
      end
    end

    def require_admin!
      return if current_user.can_manage_accounts?

      message = "Only an admin can change the library folder."
      respond_to do |format|
        format.json { render json: { error: message }, status: :forbidden }
        format.html { redirect_to settings_library_path, alert: message, status: :see_other }
      end
    end
  end
end
