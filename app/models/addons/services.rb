module Addons
  # Where a declared sidecar lives on this deployment, defined once so the env-var name cannot be
  # spelled twice and drift (a wrong name silently reads as "not deployed"; CLAUDE.md §14c).
  #
  # A manifest says which services an addon speaks to; only the host's environment says where. A
  # manifest-supplied URL would be an SSRF primitive aimed at the internal network, so the lookup
  # takes a name and builds the env key itself.
  #
  # Not part of `ServiceProxy` on purpose: that class trusts the URL it is handed and decides
  # nothing. This module is the deciding half.
  module Services
    module_function

    # The env var an operator sets to point this deployment at `name`'s sidecar. `tr("-", "_")`
    # because a manifest's service name may be kebab-case and an env var cannot portably carry a
    # hyphen.
    def env_key_for(name) = "#{name.to_s.upcase.tr('-', '_')}_SIDECAR_URL"

    # -> the configured base URL, or nil. `.presence` because Kamal's `env.clear` blanks a key
    # rather than removing it on a destination without the accessory, so "" is what an unconfigured
    # deployment looks like. An `ENV.key?` test would hand "" to URI.parse.
    def url_for(name) = ENV[env_key_for(name)].presence
  end
end
