module Tinkerex
  # The public demo's nightly reset, scheduled from config/recurring.yml. A no-op unless
  # DEMO_ACCOUNT_EMAIL is set (every other deployment runs this entry and must find nothing to do)
  # and names an account, which `bin/rails tinkerex:demo:setup` creates.
  #
  # A refusal is logged and the job returns: every refusal is a configuration the next run would
  # meet unchanged and has changed nothing, so a retry buys nothing. Anything else (a store that
  # will not answer) propagates and fails the job, which is how Solid Queue reports it.
  class DemoResetJob < ApplicationJob
    queue_as :background

    def perform
      email = Tinkerex::Demo.email
      return unless email

      user = Tinkerex::Demo.account
      unless user
        Rails.logger.warn("Tinkerex::DemoResetJob: DEMO_ACCOUNT_EMAIL is #{email}, which names " \
                          "no account; run bin/rails tinkerex:demo:setup to create it")
        return
      end

      Tinkerex::DemoReset.new(user:).call
    rescue Tinkerex::DemoReset::Refused => e
      Rails.logger.error("Tinkerex::DemoResetJob: the reset refused and changed nothing: #{e.message}")
    end
  end
end
