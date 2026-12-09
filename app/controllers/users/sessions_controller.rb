# Devise's session controller with default behaviour (unconfirmed accounts refused); subclassed
# only for the throttles. No failed sign-in locks an account (CLAUDE.md §8).
module Users
  class SessionsController < Devise::SessionsController
    # Two throttles instead of an account lock, from Tinkerex::SignInThrottle and shared with
    # V1::Devices::LoginsController. Per source, and per account per source; neither can keep the
    # owner out from another address, which a lock could. Both count in
    # config.action_controller.cache_store.
    #
    # They gate the action, not just failures: a correct guess past the limit is still refused
    # (auth_throttle_test.rb).
    TOO_MANY = -> {
      redirect_to new_user_session_path, alert: "Too many sign-in attempts. Try again later."
    }
    rate_limit(**Tinkerex::SignInThrottle::PER_SOURCE, only: :create, name: "per-source",
               by: -> { Tinkerex::SignInThrottle.source(request.remote_ip) }, with: TOO_MANY)
    rate_limit(**Tinkerex::SignInThrottle::PER_ACCOUNT, only: :create, name: "per-account",
               by: -> { Tinkerex::SignInThrottle.account_key(attempted_email, request.remote_ip) },
               with: TOO_MANY)

    private

    # `user[email]`, or nil when `user` is not a hash. A hand-made POST can send `user=x`, and
    # `params.dig` would raise on the String, a 500 where Devise would refuse the sign-in itself.
    def attempted_email
      user = params[:user]
      user[:email] if user.respond_to?(:key?)
    end
  end
end
