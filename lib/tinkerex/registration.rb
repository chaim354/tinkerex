module Tinkerex
  # Whether strangers may create accounts, and who the first account is.
  #
  # Closed by default in production. On `share` and `s3` every account indexes the same library (one
  # root, no user segment), so an open sign-up hands a stranger read, write and delete on the
  # owner's files, and `open` is refused there at boot. `open` is for chunk_remote (per-user remote
  # libraries, §8) and the managed service.
  #
  # The first account is the owner. With no user in the database the sign-up page is allowed once,
  # and the account is confirmed on the spot: a self-hoster has no mail server on day one. After that
  # the page closes (403) unless REGISTRATION=open.
  #
  # Two doors this does not govern, on purpose. `User.from_omniauth` mints a confirmed account for
  # any identity the provider vouches for, whatever the mode: enabling OMNIAUTH_ENABLED is the opt-in
  # (docs/guides/DEPLOY.md "Accounts"). And `first_owner?` is a plain `User.exists?` with no
  # database-level claim, so two sign-ups racing on an empty server could both become owners; a
  # known, accepted window.
  module Registration
    Error = Class.new(StandardError)
    MODES = %w[open closed].freeze
    SINGLE_LIBRARY_BACKENDS = %w[share s3].freeze

    def self.mode(env = ENV, production: Rails.env.production?)
      env["REGISTRATION"].presence || (production ? "closed" : "open")
    end

    # Raises for an unknown mode, and for an explicit `open` on a backend where every account is one
    # library. Returns nil when the configuration is acceptable. Reads only ENV, so it needs no app
    # constant at boot.
    #
    # The refusal keys on the operator's value, not the resolved mode. Outside production the default
    # is `open`, and bin/ci's share and s3 legs and the dev server boot development with
    # LIBRARY_BACKEND exported; keyed on `mode`, every one of those boots would be refused. Production's
    # default is closed, so an unset value never reaches this branch there
    # (test/lib/registration_test.rb).
    def self.validate!(env = ENV, production: Rails.env.production?)
      m = mode(env, production:)
      raise Error, "REGISTRATION=#{m.inspect} is not one of #{MODES.join('/')}" unless MODES.include?(m)

      backend = env["LIBRARY_BACKEND"].to_s
      if env["REGISTRATION"] == "open" && SINGLE_LIBRARY_BACKENDS.include?(backend)
        raise Error, "REGISTRATION=open is refused on LIBRARY_BACKEND=#{backend}: every account " \
                     "indexes the same library there, so an open sign-up hands a stranger the " \
                     "owner's files. Leave it closed (the first account is the owner and admin, " \
                     "who adds more under Settings -> Users) or deploy chunk_remote."
      end
      nil
    end

    def self.open?(env: ENV, users_exist: User.exists?)
      mode(env) == "open" || !users_exist
    end

    def self.first_owner?(users_exist: User.exists?) = !users_exist

    # What the sign-up page should tell the visitor.
    def self.state(mode: self.mode, users_exist: User.exists?, mail_configured: MailSettings.deliverable?)
      return :first_owner unless users_exist
      return :closed if mode == "closed"

      mail_configured ? :open : :open_no_mail
    end
  end
end
