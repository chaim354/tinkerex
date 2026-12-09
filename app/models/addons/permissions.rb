module Addons
  # What an addon asks for. Distinct from Addons::Host::CAPABILITIES: a capability is what this
  # host can do, a permission is what an addon declares it wants. They share some names and will
  # diverge.
  #
  # Declared and displayed, not enforced (docs/addon-api-v1.md): nothing here gates a request. A
  # permission list on a gallery card looks like a boundary; this one is the author's statement of
  # intent.
  module Permissions
    module_function

    LABELS = {
      "library:read"  => "Read files from your library",
      "library:write" => "Write files to your library",
      "state"         => "Save and reload its own settings",
      "project:read"  => "See which project you are working in"
    }.freeze

    # `service:<name>` and `data:read:<addon>/<collection>` carry a value, so they cannot be table
    # entries. Handled by pattern; anything still unmatched falls through to its raw name.
    SERVICE_PREFIX = "service:".freeze

    def label_for(name)
      name = name.to_s
      return LABELS[name] if LABELS.key?(name)
      return "Call the #{name.delete_prefix(SERVICE_PREFIX)} service" if name.start_with?(SERVICE_PREFIX)

      # An unknown permission shows the author's own spelling rather than nothing, so the card
      # cannot understate what was asked for.
      name
    end
  end
end
