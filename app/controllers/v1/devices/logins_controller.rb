module V1
  module Devices
    # POST /v1/devices/login — device enrolment by login (the Dropbox model). Its sibling door,
    # an authenticated device adding another, is V1::DevicesController#create; what the two share
    # is V1::DeviceEnrolment.
    class LoginsController < V1::BaseController
      include V1::DeviceEnrolment

      # Device-login enrollment is the ONE v1 endpoint that authenticates by human
      # credentials, not a device token — so skip the Bearer gate here.
      skip_before_action :authenticate_device!

      # THE SAME TWO THROTTLES AS THE WEB SIGN-IN (users/sessions_controller.rb), from the same
      # numbers (Tinkerex::SignInThrottle), so the two human-credential doors agree: per SOURCE, and per
      # ACCOUNT PER SOURCE. THEY REPLACED DEVISE :lockable's LOCK, AND THIS COMMENT USED TO CLAIM THE
      # PER-IP LIMIT ALONE STOPPED "an attacker from locking a known account over and over". It did
      # not. The limit allowed ten attempts per window, and the lock fired at ten, so one IP locked
      # any known account, here and on the web, and could re-lock it every hour (pentest M4b). Nothing
      # locks now, and a stranger's misses cost only the stranger's own source. They gate the ACTION,
      # not just failures: a correct guess on attempt 11 is still refused. Pinned by
      # test/integration/v1/device_login_throttle_test.rb and device_login_test.rb.
      TOO_MANY = -> { render json: { error: "too_many_attempts" }, status: :too_many_requests }
      rate_limit(**Tinkerex::SignInThrottle::PER_SOURCE, only: :create, name: "per-source",
                 by: -> { Tinkerex::SignInThrottle.source(request.remote_ip) }, with: TOO_MANY)
      rate_limit(**Tinkerex::SignInThrottle::PER_ACCOUNT, only: :create, name: "per-account",
                 by: -> { Tinkerex::SignInThrottle.account_key(params[:email], request.remote_ip) },
                 with: TOO_MANY)

      # POST /v1/devices/login { email, password, device_name } -> a device token, the library it
      # opens, and a sync grant where there is something to sync.
      # Authenticates the human credentials via Devise (confirmable enforced; no account locks), then
      # mints a Device. One generic 401 for unknown/bad/unconfirmed (no enumeration). The password
      # crosses the wire once (TLS); the client stores only the returned token.
      def create
        email    = params.require(:email)
        password = params.require(:password)
        user = User.find_for_authentication(email: email)
        return render(json: DEMO_REFUSAL, status: :forbidden) if Tinkerex::Demo.demo?(user)

        # valid_for_authentication? runs the password check (lockable's bookkeeping is off:
        # lock_strategy :none). active_for_authentication? enforces confirmable. Both must pass.
        authed =
          user&.valid_for_authentication? { user.valid_password?(password) } &&
          user.active_for_authentication?

        unless authed
          return render json: { error: "invalid_credentials" }, status: :unauthorized
        end

        # authenticate -> grant -> register -> render. The order is the 503 rule in V1::DeviceEnrolment.
        name = params[:device_name].presence || "device"
        sync = sync_grant_for(user, name)
        # The sibling's id is kept so a later revoke can reach the sync server (Device.register!).
        device = Device.register!(user:, name:, sync_device_id: sync&.fetch(:device_id))
        render json: {
          user_id: user.id, device_id: device.id,
          device_token: device.plaintext_token, head_seq: user.head_seq,
          library: library_info, sync:
        }, status: :created
      end
    end
  end
end
