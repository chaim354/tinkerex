# What every per-addon door under /tools/:key shares: the addon resolved from the route, the
# params-wrapping and port-refusal rules, and the one data scope every saved-state read and write
# resolves through (docs/invariants/addons.md).
module AddonDoor
  extend ActiveSupport::Concern

  included do
    before_action :load_addon

    # Params wrapping off, which Tools::AddonServicesController depends on. Rails 8 turns JSON
    # wrapping on in the framework (no initializer in this repo), and it merges a copy of the whole
    # body into `request.request_parameters` under an `addon` key, which the service proxy forwards
    # verbatim: every sidecar call would carry a second copy of itself. Nothing else here relies on
    # wrapping.
    wrap_parameters format: []

    # The port's refusals, mapped once, so a routine refusal is not a 500 (§14a: a clobber is
    # UnsupportedOperation, an unmounted share is FetchError).
    #
    # JSON with a real status, never a redirect: the bundle's `fetch` branches on `res.ok` and follows
    # a 302, so a redirect would report "Saved." over a save that did not happen.
    #
    # NotImplementedError is absent on purpose: it is a wiring bug and must stay a loud 500
    # (LibraryCapabilities).
    rescue_from FileLayer::UnsupportedOperation do |e|
      render json: { error: "unsupported_operation", message: e.message },
             status: :unprocessable_entity
    end

    rescue_from FileLayer::FetchError do
      render json: { error: "fetch_error", message: "Couldn't reach your library. Try again." },
             status: :service_unavailable
    end

    # 422, not 404: a 404 on the save endpoint reads as "this endpoint is gone". A stale destination
    # folder never reaches here (it resolves to the library root before any port call), and reserved
    # output names are refused at the door by #parse_files on every backend. What is left is a folder
    # tombstoned between the lookup and the write. Every other NotFound the write can raise is closed
    # before it: the addon size cap sits below the port's, and the door's leaf-name check is stricter
    # than the port's. Raise the addon cap past the port's and oversized saves land here. The message
    # still names the reserved-name cause; keep it wider than the arm rather than trimming it on an
    # unreachability argument (§14e).
    rescue_from FileLayer::NotFound do
      render json: { error: "not_found",
                     message: "Your library refused that write. Rename the output if it is named " \
                              "like a system file, or try again." },
             status: :unprocessable_entity
    end
  end

  private

  def load_addon
    @addon = Addons::Registry.find(params[:key])
    head :not_found unless @addon
  end

  # The data scope every state read and write in the addon doors must go through, including
  # #create's `create!`: a drifted scope there would file rows under the wrong key silently.
  #
  # Scoped by `states_key`, not `key`: `states_key` is the data scope and `key` builds routes, and
  # they differ when a manifest shares another addon's saves (Addons::Registry#build). This only
  # stops a manifest redirecting its own saves by declaration; it is not a boundary between addons,
  # since a bundle runs same-origin and can call another addon's door directly. The `current_user`
  # half is the real protection.
  def addon_states = current_user.addon_states.for_addon(@addon.states_key)

  # One saved state by a client-supplied id, or nil.
  #
  # It renders and raises nothing because callers disagree about a miss: where the id says where to
  # write or whose history to serve, the caller answers 404; where it is a hint about what to open
  # (#addon_ctx, #destination_from_outputs), the caller falls through. Do not move a render in here:
  # every stale `?state=` bookmark would start 404ing the tool instead of opening it empty, and
  # nothing would raise to tell you.
  #
  # Only a String or an Integer: an array param becomes an `IN` and silently resolves to whichever
  # row comes first, and on the save door that writes. Integer is allowed because a JSON body keeps
  # JSON's types. The string is cast, not validated (`"1abc"` finds state 1), which is harmless
  # inside both scopes and matches `find(params[:id])`.
  def find_addon_state(raw)
    return nil unless raw.is_a?(String) || raw.is_a?(Integer)

    addon_states.find_by(id: raw)
  end

  # 404, never a fallback to creating: creating would file a revision of an existing design as an
  # unrelated one. JSON with a real status for the `fetch` reason above. One answer for no such id,
  # another user's, another addon's and a malformed one, so this door cannot reveal which ids exist.
  # Tools::AddonFilesController#render_file_not_found uses the same `not_found` code for a different
  # meaning, so key on the endpoint, not the code alone.
  def render_no_such_state
    render json: { error: "not_found", message: "No such saved item for this addon." },
           status: :not_found
  end
end
