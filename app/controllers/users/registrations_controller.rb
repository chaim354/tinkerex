# Devise registration (sign-up). A new account is created unconfirmed and cannot sign in until it
# confirms by email. The exception is the server's first account, the owner, confirmed on the spot
# (build_resource below).
module Users
  class RegistrationsController < Devise::RegistrationsController
    # Bounds automated signup floods (each one sends an email). Looser than the sign-in limit on
    # purpose: a household or office behind one NAT address may create several accounts at once.
    rate_limit to: 5, within: 15.minutes, only: :create,
               with: -> {
                 redirect_to new_user_registration_path,
                             alert: "Too many sign-up attempts. Try again later."
               }

    # Closed by default in production (Tinkerex::Registration). A closed server answers with a 403
    # that says so, not a 404, so a visitor learns to ask whoever runs the box.
    before_action :require_registration_open!, only: %i[new create]

    # The shared demo account keeps its email, password and existence (Tinkerex::Demo). Runs after
    # Devise's prepended authenticate_scope!, so it reads the signed-in account.
    before_action :refuse_demo_account!, only: %i[update destroy]

    DEMO_ACCOUNT_REFUSAL = "This is the shared demo account: its email and password can't be " \
                           "changed and it can't be deleted. It resets every night.".freeze

    LAST_ADMIN_REFUSAL = "You are this server's only admin. Make another account an admin under " \
                         "Settings → Users before deleting yours.".freeze

    # The Delete section's two password refusals, in the page's words rather than Devise's.
    DELETE_PASSWORD_BLANK = "Type your password to delete this account.".freeze
    DELETE_PASSWORD_WRONG = "That is not your current password, so nothing was deleted.".freeze

    # A mail failure must not look like a broken app, because the account already exists: Devise
    # mails from an after_commit, so the row is saved before SMTP is tried. A 500 here would leave an
    # unconfirmed account whose retry says "email has already been taken", a lockout with no way out.
    # A self-hosted box often has no mail server at all.
    #
    # `Net::SMTPError` is a module every Net::SMTP exception includes. Deliberately not
    # `StandardError`: a bug in a mailer template must keep raising, not become a notice about email.
    MAIL_DELIVERY_ERRORS = [
      Net::SMTPError, Net::OpenTimeout, Net::ReadTimeout, SocketError, IOError,
      Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::ETIMEDOUT
    ].freeze

    rescue_from(*MAIL_DELIVERY_ERRORS) do |e|
      Rails.logger.error("sign-up confirmation email failed: #{e.class}: #{e.message}")
      redirect_to new_user_session_path, alert: <<~MSG.squish
        Your account was created, but the confirmation email could not be sent, so you cannot sign
        in yet. If you run this server, configure a mail server and then use "Didn't receive
        confirmation instructions?" below to send it again. Otherwise ask whoever runs it.
      MSG
    end

    # Land on the sign-in page directly. Devise's default (root) is gated, so the bounce through it
    # consumes the "check your email" notice and shows "You need to sign in or sign up" instead
    # (registration_flow_test.rb).
    def after_inactive_sign_up_path_for(_resource) = new_user_session_path

    # A web sign-up must supply a password. The model allows passwordless accounts (OmniAuth, the
    # device bootstrap), so the check lives at this boundary rather than in `password_required?`,
    # which would break every programmatic passwordless create.
    def create
      if params.dig(:user, :password).blank?
        build_resource(sign_up_params)
        resource.errors.add(:password, :blank)
        clean_up_passwords(resource)
        set_minimum_password_length
        respond_with_navigational(resource) { render :new, status: :unprocessable_entity }
        return
      end

      # The first account triggers the first scan. Decided before super, because once the owner
      # exists first_owner? is false forever. See Library::ScanJob.enqueue_first_for for why this is
      # a door's job and not a User callback.
      first = Tinkerex::Registration.first_owner?
      super do |user|
        Library::ScanJob.enqueue_first_for(user) if first && user.persisted?
      end
    end

    # Deleting an account cascades through the whole library catalog, projects and devices with no
    # undo, so it requires the current password, the same bar as changing a password. Not a
    # before_action: a refusal re-renders the Account page with the resource #edit renders.
    #
    # A refusal goes in `@delete_error`, which only the Delete section reads, never on
    # `resource.errors`, which would show it under the unrelated update form (account_page_test.rb).
    def destroy
      # The last admin cannot delete their account while anyone else is here, or nobody could manage
      # accounts. Asked before the password, because no password makes it right. The demo account
      # can never be an admin, so it does not count as anyone else.
      others = User.where.not(id: resource.id).where.not(email: Tinkerex::Demo.email.to_s)
      return refuse_delete(LAST_ADMIN_REFUSAL) if resource.last_account_manager? && others.exists?

      supplied = params.dig(:user, :current_password).to_s
      if resource.valid_password?(supplied)
        super
      else
        refuse_delete(supplied.blank? ? DELETE_PASSWORD_BLANK : DELETE_PASSWORD_WRONG)
      end
    end

    protected

    # Saving lands back on the Account page. A password change that drops the session still goes
    # to sign-in, as Devise's own answer does, because this page needs a session.
    def after_update_path_for(resource)
      sign_in_after_change_password? ? edit_user_registration_path : super
    end

    # The first account is the owner: confirmed on the spot (a self-hoster has no mail server on day
    # one) and the admin. Both must be set before save, hence build_resource rather than a callback,
    # and decided here rather than in User, which would also make the demo account and every test's
    # first user an admin. sign_up_params cannot ask for admin. Protected, as Devise's own is: a
    # public method on a controller is an action.
    def build_resource(hash = {})
      super
      # Every sign-up sees the onboarding wizard once, so this sits above the first-owner return. A
      # door, not a User callback, for the same reason as the admin flag.
      resource.onboarding_pending = true
      return unless Tinkerex::Registration.first_owner?

      resource.skip_confirmation!
      resource.admin = true
    end

    private

    def refuse_delete(message)
      @delete_error = message
      clean_up_passwords(resource)
      set_minimum_password_length
      respond_with_navigational(resource) { render :edit, status: :unprocessable_entity }
    end

    def require_registration_open!
      return if Tinkerex::Registration.open?

      render "users/registrations/closed", status: :forbidden
    end

    def refuse_demo_account!
      return unless Tinkerex::Demo.demo?(current_user)

      redirect_to edit_user_registration_path, alert: DEMO_ACCOUNT_REFUSAL, status: :see_other
    end
  end
end
