module Addons
  # What this host can do, as one server-side definition. Serialized into the addon shell's ctx and
  # returned by the SDK's `host.capabilities()`, so a bundle never carries a second copy.
  #
  # A capability is named here before it is built, answered `false`: that is the compatibility
  # mechanism, letting an addon degrade until the host answers true. Every value must be a real
  # boolean, since a missing key or nil cannot be told apart from "deliberately off" in JS.
  #
  # LEVEL is what a manifest's `min_host` is compared against. Bump it in the same commit that
  # flips a capability to true, never afterwards: an addon has no other way to require a
  # capability, and `api_version` equality cannot express "needs host >= X"
  # (docs/invariants/addons.md).
  module Host
    module_function

    # A feature that extends an existing door gets a level, not a capability: a capability that is
    # true exactly when another is true carries no information. So:
    #
    # 2 — the file plane: turned `library:read` and `pick:file` on. Its binary-output part is the
    #     level-only change: the save door (`library:write`) accepts a second wire shape, and
    #     `LEVEL >= 2` is what tells a bundle it may send bytes (docs/addon-api-v1.md §3).
    # 3 — state revisions: the save door honours an optional `state_id` and revises that item; the
    #     states list carries each item's `revision`, and the revisions door serves its history.
    #     `state:crud` stays false: it means creating, updating and deleting states directly, and a
    #     revising save writes library bytes.
    # 4 — "Open with": a file page links to every tool whose manifest `opens` its extension, and the
    #     tool page resolves `?file=` into `host.launch.fileId`/`fileName` (null on an older host).
    #     A tool should not require it: an older host ignores `opens` and the tool works through its
    #     own picker, so host and bundles deploy in either order.
    LEVEL = 4

    CAPABILITIES = {
      "library:write"   => true,   # POST /tools/:key — the save door
      "library:read"    => true,   # GET /tools/:key/file/:node_id — PR 5
      "state:list"      => true,   # GET /tools/:key/states
      "state:crud"      => false,  # PR 3
      "data"            => false,  # PR 4 — addon-owned collections
      "maker:read"      => false,  # deferred (spec §13)
      "project:current" => false,  # PR 3
      "service"         => true,   # the sidecar proxy
      "pick:folder"     => true,   # ctx.chooseFolder, already shipped
      "pick:file"       => true    # ctx.chooseFile — PR 5
    }.freeze

    def capabilities = CAPABILITIES
  end
end
