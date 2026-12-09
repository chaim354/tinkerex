require "pathname"

module Tinkerex
  # Where kamal resolves a secret, and which destinations there are: the one definition, for the
  # failure §14g exists to prevent (docs/invariants/deploy-secrets.md). Kamal expands `$(…)` through
  # Ruby backticks, which discard exit status, so a locked vault deploys an empty credential.
  # bin/secrets-preflight resolves every name this walk collects and refuses an empty one, so a name
  # the walk never collects deploys unchecked under "Safe to deploy.".
  #
  # Two readers, one answer: bin/secrets-preflight and test/deploy_hygiene_test.rb. Never copy the
  # walk back into a reader. Widen it here, and widen the oracle in deploy_hygiene_test.rb ("the
  # shared walk covers every site …"), which plants a name at every arm, in the same commit.
  #
  # Reads config only; no secret is resolved here, which is what keeps deploy_hygiene_test.rb static
  # and runnable without 1Password.
  #
  # Plain Ruby and checkout-only: the preflight loads it without Rails. Zeitwerk still eager-loads
  # lib/tinkerex, so this file defines exactly Tinkerex::DeploySecrets and requires kamal only inside
  # `required`: kamal is `require: false` and must never load in the web process.
  module DeploySecrets
    # Every destination kamal can deploy. nil is the base (`kamal deploy`, no -d): config/deploy.yml
    # alone, the chunk_remote deployment. test/lib/deploy_secrets_test.rb holds this equal to the
    # config/deploy.<name>.yml files present.
    DESTINATIONS = [ nil, "s3", "share", "ovh" ].freeze

    def self.label(destination) = destination || "base"

    # Every secret name kamal will resolve for `destination`, read off the merged config so it cannot
    # drift from what kamal looks up. Kamal's merge replaces arrays wholesale (which is why each
    # overlay re-declares RAILS_MASTER_KEY), and the merged config reflects that, not an invented union.
    def self.required(destination, config_file:)
      require "kamal"
      config = Kamal::Configuration.create_from(config_file: Pathname(config_file), destination: destination)
      keys = names(config.raw_config)
      raise "no secret keys resolved for #{label(destination)} — raw_config shape changed?" if keys.empty?

      keys
    end

    # String keys throughout, never symbols: raw_config answers `dig("env", "secret")` but nil for
    # `dig(:env, :secret)`. A symbol-keyed walk returns [] everywhere, and the preflight would report
    # "0 secrets, all fine", the one wrong answer it must never give.
    def self.at(node, *path)
      path.reduce(node) { |value, key| value.is_a?(Hash) ? value[key] : nil }
    end

    # Every place kamal 2.12.0 resolves a secret, each arm named for the file it mirrors. The list of
    # sites is hand-maintained: add an arm when kamal grows a site, since nothing else in this repo
    # will notice. Every traversal tolerates an absent member; a destination need not declare a role,
    # accessory, proxy or builder.
    def self.names(raw)
      roles       = at(raw, "servers").is_a?(Hash)     ? at(raw, "servers").values     : []
      accessories = at(raw, "accessories").is_a?(Hash) ? at(raw, "accessories").values : []

      # env.secret — root (env.rb:35), per env tag (configuration.rb:286), per role (role.rb:20),
      # per accessory (accessory.rb:126). An entry may be `VAR:SECRET`, and kamal looks up the part
      # after the colon (Env#extract_alias) — the first half names the container's env var, not a key.
      envs = [ at(raw, "env"), *at(raw, "env", "tags").to_h.values,
               *roles.map { |role| at(role, "env") }, *accessories.map { |acc| at(acc, "env") } ]
      keys = envs.flat_map { |env| Array(at(env, "secret")) }.map { |key| key.to_s.split(":", 2).last }

      # registry password and username, root (registry.rb:35) and per accessory (accessory.rb:141).
      # Only the Array form is a secret reference (Registry#lookup); a bare String is the literal
      # value, as deploy.yml's `username:` is. Collecting it would report a missing secret and block
      # every deploy.
      registries = [ at(raw, "registry"), *accessories.map { |acc| at(acc, "registry") } ]
      keys += registries.flat_map { |reg| [ at(reg, "password"), at(reg, "username") ] }
                        .grep(Array).map(&:first)

      # Custom proxy TLS material — root and per role (proxy.rb:41,47), per accessory
      # (accessory.rb:135). A role's `proxy:` specialization can be `true`/`false` rather than a hash.
      proxies = [ at(raw, "proxy"), *roles.map { |role| at(role, "proxy") },
                  *accessories.map { |acc| at(acc, "proxy") } ]
      keys += proxies.flat_map { |p| [ at(p, "ssl", "certificate_pem"), at(p, "ssl", "private_key_pem") ] }

      # builder.secrets (builder.rb:73): read the raw key list. Never call `config.builder.secrets`,
      # which resolves each one: that moves the vault hit into collection and makes the hygiene test
      # need a vault.
      keys += Array(at(raw, "builder", "secrets"))

      # ssh.key_data (ssh.rb:43-44). Kamal falls back to an entry as an inline literal key when the
      # secrets do not define it; that deprecated spelling is reported missing here on purpose, since
      # loud beats an empty key reaching an ssh handshake.
      keys += Array(at(raw, "ssh", "key_data"))

      keys.compact.uniq
    end
  end
end
