module V1
  module Devices
    # POST /v1/devices/login: device enrolment by email and password. Its sibling, an authenticated
    # device adding another, is V1::DevicesController#create; both use V1::DeviceEnrolment.
    class LoginsController < V1::BaseController
      include V1::DeviceEnrolment

      # The one v1 endpoint that authenticates by human credentials, so no device token is required.
      skip_before_action :authenticate_device!

      # The same two throttles as the web sign-in, from Tinkerex::SignInThrottle, so both
      # human-credential doors agree: per source, and per account per source. No failed sign-in
      # locks an account (CLAUDE.md §8), so a stranger's misses cost only the stranger's own source.
      # They gate the action, not just failures: a correct guess past the limit is still refused
      # (device_login_throttle_test.rb).
      TOO_MANY = -> { render json: { error: "too_many_attempts" }, status: :too_many_requests }
      rate_limit(**Tinkerex::SignInThrottle::PER_SOURCE, only: :create, name: "per-source",
                 by: -> { Tinkerex::SignInThrottle.source(request.remote_ip) }, with: TOO_MANY)
      rate_limit(**Tinkerex::SignInThrottle::PER_ACCOUNT, only: :create, name: "per-account",
                 by: -> { Tinkerex::SignInThrottle.account_key(params[:email], request.remote_ip) },
                 with: TOO_MANY)

      # POST /v1/devices/login { email, password, device_name } -> a device token, the library it
      # opens, and a sync grant where there is something to sync. One generic 401 for unknown, wrong
      # or unconfirmed (no enumeration). The client stores only the returned token.
      def create
        email    = params.require(:email)
        password = params.require(:password)
        user = User.find_for_authentication(email: email)
        return render(json: DEMO_REFUSAL, status: :forbidden) if Tinkerex::Demo.demo?(user)

        # valid_for_authentication? runs the password check; active_for_authentication? enforces
        # confirmable. Both must pass.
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
