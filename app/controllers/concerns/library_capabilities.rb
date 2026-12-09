# What this deployment's library backend can do, for the callers that must not lie about it: views
# (which hide what the backend cannot do) and the API (which answers 501 instead of pretending).
#
# The 501 is a capability check before the call, never a rescue. Do not add a backstop
# `rescue NotImplementedError` (§14a):
#
#   1. NotImplementedError is a ScriptError, not a StandardError, so `rescue => e` and ActiveJob's
#      retry_on/discard_on do not catch it. A rescue-based gate silently fails to exactly the 500
#      it was meant to prevent.
#   2. It would be wrong: a NotImplementedError from a write usually means the caller used the wrong
#      door (chunk_remote takes uploads through the two-phase flow), not that the deployment cannot
#      do it. A 501 would send the caller away instead of exposing the bug.
#   3. It would catch NotImplementedError from anywhere below, including a boot-level s3
#      misconfiguration, and launder it into a routine-looking response.
#
# So NotImplementedError stays loud and reaches the error tracker. Every 501 here is a request for a
# capability the deployment truly lacks.
module LibraryCapabilities
  extend ActiveSupport::Concern

  # What a deployment without each capability cannot do, in the operator's terms. One sentence per
  # capability, because a shared message ends up pointing callers at a door that cannot help them.
  # ASCII on purpose: these are API response bodies.
  CAPABILITY_ABSENT = {
    versioned: "this deployment keeps no file history, so there is nothing to list or restore.",
    syncable: "this deployment does not sync files to devices.",
    port_writable: "this deployment does not take file bytes through the server."
  }.freeze

  included do
    # A method rather than an ivar, because ERB has no type checker: `@caps&.versioned` on a nil
    # ivar is silently falsy and the feature vanishes, while `capabilities.versioned?` raises if the
    # helper is missing or the predicate misspelled. A gate should fail loudly, not open.
    helper_method :capabilities
  end

  class_methods do
    # Gate an action on a capability. Renders 501 with { error: }, V1::BaseController's shape, so the
    # API has one response idiom.
    #
    # `hint` names the door that does work, where one exists: a caller must not read "no" as
    # "uploads are off" when the answer is "uploads go the other way".
    def require_capability!(capability, hint: nil, **options)
      explanation = CAPABILITY_ABSENT.fetch(capability)
      before_action(**options) do
        unless capabilities.public_send(:"#{capability}?")
          render json: { error: [ "#{capability}_unavailable:", explanation, hint ].compact.join(" ") },
                 status: :not_implemented
        end
      end
    end
  end

  private

  def capabilities = FileLayer.current.capabilities
end
