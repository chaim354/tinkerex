module Tools
  # The params behind any addon state, as a `.params.json` download of the whole `data` hash.
  # Addon-agnostic on purpose: `data` is each addon's own shape, so nothing here branches on it.
  # `generator` inside it is what makes the download self-describing.
  class AddonParamsController < BaseController
    # `current_user.addon_states.find` is the tenant scope: another user's id is a 404 by
    # construction, not by a check someone can forget.
    def show
      state = current_user.addon_states.find(params[:id])
      send_data JSON.pretty_generate(state.data),
                type: "application/json", disposition: "attachment", filename: filename_for(state)
    end

    private

    # `name.parameterize` can come back blank (a name of only emoji or punctuation), hence the
    # addon-key fallback. This is a download hint, not a library name.
    def filename_for(state)
      "#{state.name.parameterize.presence || state.addon_key}-#{state.id}.params.json"
    end
  end
end
