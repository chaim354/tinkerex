# The marketing landing: what a stranger sees at `/` on the public demo's box, and nowhere else (the
# route asks Tinkerex::Landing.enabled?). It stands on ActionController::Base, not
# ApplicationController, because every ApplicationController descendant must authenticate
# (architecture_invariants_test.rb); a page nobody signs in to see stands outside that tree rather
# than skipping the callback. Not in Public:: either: its Try the demo form's CSRF token writes the
# session, which Public:: may never touch (§14d). It reads no user.
class LandingsController < ActionController::Base
  layout "application"

  def show
    # The demo button exists only while there is an account to sign into.
    @demo_available = Tinkerex::Demo.available?
  end
end
