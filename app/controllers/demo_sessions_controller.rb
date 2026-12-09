# POST /demo: the public demo's one click (Tinkerex::Demo). Signs the visitor into the shared demo
# account with a plain session, no remember-me, so closing the browser ends it.
#
# A Devise controller, not an ApplicationController one with a skip: every ApplicationController
# descendant must authenticate (architecture_invariants_test.rb, §14d), and a sign-in must be
# reachable signed out. That is also why its route sits inside `devise_scope :user`.
#
# 404 when there is no demo, so the URL answers as if it did not exist. Enabled but with no account
# is an unfinished setup, so that case is also logged.
class DemoSessionsController < DeviseController
  # Per IP: each click writes the shared row (trackable). Far past a person, well inside a classroom
  # behind one NAT address.
  rate_limit to: 20, within: 1.minute, only: :create,
             with: -> {
               redirect_to new_user_session_path,
                           alert: "Too many demo sign-ins from your network. Try again in a minute."
             }

  def create
    return head(:not_found) unless Tinkerex::Demo.enabled?

    account = Tinkerex::Demo.account
    if account.nil?
      Rails.logger.warn("[demo] DEMO_ACCOUNT_EMAIL names no account, so POST /demo answers 404. " \
                        "Create it with: bin/rails tinkerex:demo:setup")
      return head(:not_found)
    end

    # On share and s3 every account indexes the one library, so signing a stranger into the demo
    # beside another account would hand them that account's files. The page shows no button then;
    # a hand-posted click gets the same refusal.
    others = Tinkerex::DemoReset.accounts_sharing_library(except: account)
    if others.positive?
      Rails.logger.warn("[demo] #{others} other #{others == 1 ? 'account shares' : 'accounts share'} " \
                        "the demo's library, so POST /demo answers 404 until they are removed")
      return head(:not_found)
    end

    # Lockable must not become an off switch: the address is public, so ten bad passwords at the
    # ordinary form would lock it and refuse every click. Nobody signs into the demo with a password.
    account.unlock_access! if account.access_locked?
    # As Devise's SessionsController#create does: a fresh session is never a timed-out one.
    request.env["devise.skip_timeout"] = true
    sign_in(:user, account)
    redirect_to after_sign_in_path_for(account), status: :see_other
  end
end
