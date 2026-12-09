module Tools
  # GET /tools/:key/states — an addon's saved states for the current user.
  class AddonStatesController < BaseController
    include AddonDoor

    # The addon's own saved states, for the current user, as JSON. A bundle has no database access —
    # this is how it lists (and relinks the output files of) a user's prior saves. Scoped BOTH ways,
    # by `states_key` AND by current_user — see AddonDoor#addon_states, which owns that argument for
    # every state read and write in the addon doors, including what the addon_key half is NOT (a
    # boundary between addons).
    #
    # ONE ENTRY PER SAVED ITEM, AND `revision` IS AN ADDITIVE KEY ON IT — never a `revisions` array.
    # A revision must not look like a second saved thing here, or a gallery built from this list
    # turns one design back into the growing pile the revision feature exists to end; and the
    # history is served lazily by Tools::AddonStateRevisionsController rather than inlined, so a
    # gallery does not pay for
    # histories nobody expanded. Both halves are what keep every already-published bundle working
    # across the change (§14c: publishing a bundle IS the deploy, Rails is never rebuilt).
    def index
      states = addon_states.includes(:files).order(updated_at: :desc, id: :desc)
      render json: states.map { |s|
        { id: s.id, name: s.name, data: s.data, updated_at: s.updated_at, revision: s.revision,
          files: s.files.map { |f| { node_id: f.node_id, role: f.role } } }
      }
    end
  end
end
