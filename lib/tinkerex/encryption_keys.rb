module Tinkerex
  # Active Record encryption keys from the environment, for a deployment that has no master key.
  # Rails reads these only from credentials, and this app's committed credentials can be opened only
  # by the author. A value set in an initializer is splatted over the credential, so keys are
  # returned only when present: a nil would win too and break every credentials-based deployment.
  module EncryptionKeys
    NAMES = %w[primary_key deterministic_key key_derivation_salt].freeze

    def self.from_env(env = ENV)
      NAMES.each_with_object({}) do |name, keys|
        value = env["ACTIVE_RECORD_ENCRYPTION_#{name.upcase}"].to_s
        keys[name.to_sym] = value if value.present?
      end
    end
  end
end
