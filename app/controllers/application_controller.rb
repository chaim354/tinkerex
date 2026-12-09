class ApplicationController < ActionController::Base
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Default-deny: the web app is session-authed (CLAUDE.md §14d), so a new subclass is private from
  # the moment it exists. architecture_invariants_test.rb checks every descendant's callback chain.
  # Auth runs before any subclass's callbacks (capability gates, set_project and the like).
  #
  # The `unless:` is insurance, not a guard: Devise's generated `authenticate_user!` already no-ops
  # in Devise controllers, so no test can tell the two spellings apart. Keep it anyway, so the
  # anonymous sign-in pages do not depend on that Devise internal.
  #
  # This does not reach ActiveStorage::BaseController; §15's direct_uploads hole is closed by the
  # route shadow.
  before_action :authenticate_user!, unless: :devise_controller?

  # A fresh share install confirms its library folder before anything else. While
  # Tinkerex::LibraryRoot.pending?, an HTML request goes to /settings/library (that page and Help
  # skip this), any other read answers as itself, and any other write is refused 409, so no JSON
  # door can scan, upload or file into a folder nobody chose. After authentication, so a signed-out
  # visitor meets the sign-in page first. Public:: never reaches here (§14d).
  before_action :require_library_folder!,
                if: -> { !devise_controller? && user_signed_in? && Tinkerex::LibraryRoot.pending? }

  # The top bar renders on every signed-in page and needs both: which upload flow this deployment
  # drives (`capabilities.port_writable?`) and which folder it uploads into.
  include LibraryCapabilities
  include FolderDestination

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  # After sign-in, land on Recent (root). Devise's default too, stated so nobody has to know that.
  def after_sign_in_path_for(_resource)
    root_path
  end

  private

  def require_library_folder!
    if request.format.html?
      redirect_to settings_library_path
    elsif !request.get? && !request.head?
      render json: { error: "Choose the library folder first, at #{settings_library_path}." }, status: :conflict
    end
  end
end
