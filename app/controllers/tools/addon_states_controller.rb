module Tools
  # GET /tools/:key/states: an addon's saved states for the current user. A bundle has no database
  # access, so this is how it lists, and relinks the output files of, a user's prior saves. Scoped by
  # `states_key` and by current_user (AddonDoor#addon_states owns that argument).
  class AddonStatesController < BaseController
    include AddonDoor

    # One entry per saved item, with `revision` as an additive key, never a `revisions` array: a
    # revision must not look like a second saved thing, or a gallery turns one design back into a
    # pile. The history is served lazily by AddonStateRevisionsController. Both keep already-published
    # bundles working, since publishing a bundle is the deploy and Rails is never rebuilt (§14c).
    def index
      states = addon_states.includes(:files).order(updated_at: :desc, id: :desc)
      render json: states.map { |s|
        { id: s.id, name: s.name, data: s.data, updated_at: s.updated_at, revision: s.revision,
          files: s.files.map { |f| { node_id: f.node_id, role: f.role } } }
      }
    end
  end
end
