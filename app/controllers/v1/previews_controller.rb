module V1
  # Previews over the API, scoped through current_user. The asset bytes are served from the
  # ActiveStorage blob URL in the JSON, never through Rails (§15).
  class PreviewsController < V1::BaseController
    def index
      previews = current_user.previews
                   .for_node(params[:node_id])
                   .for_version(params[:version_id])
                   .of_kind(params[:kind])
                   .order(updated_at: :desc)
      render json: { previews: previews.map { |p| preview_json(p) } }
    end

    # Enqueue, or return the existing, preview for a node and kind. Idempotent per (node, kind):
    # there is one row per pair, repointed as content moves, so `version_id` records what the asset
    # was rendered from rather than something a client chooses.
    #
    # The lifecycle is `Previews::Enqueue`'s; never inline it here, or its staleness rules drift.
    # After a renderer bump this answers `ready` (the old picture stays served while it rebuilds).
    #
    # `skip_unrenderable: false` is this door's own policy: an API client must get a pollable row
    # for a name no renderer handles, so it can observe the terminal `unsupported` the job writes.
    # Only the job can tell "no renderer for this type" from "toolchain missing on this box".
    def create
      attrs = preview_params
      return if refuse_stale_version!(attrs)

      node_id = attrs[:node_id]
      kind    = attrs.fetch(:kind, "thumbnail")
      # Asked before the call, because Enqueue saves and `new_record?` is gone afterwards. The
      # 201/200 split is this endpoint's contract.
      existed = current_user.previews.exists?(node_id: node_id, kind: kind)

      preview = ::Previews::Enqueue.call(
        user: current_user, node_id: node_id, name: preview_name(attrs),
        version_id: attrs[:version_id], kind: kind, skip_unrenderable: false
      )

      render json: preview_json(preview), status: (existed ? :ok : :created)
    end

    private

    # The name the renderer is chosen by. A client may send only a `node_id`, which is a UUID with no
    # extension, so the node row is consulted, as GeneratePreviewJob does.
    #
    # Do not shorten this to `attrs[:filename] || attrs[:node_id]`: a bare UUID passed as an explicit
    # filename wins over the job's own lookup, and every real file would be marked `unsupported`.
    # renderer_revision_test.rb pins it with a UUID.
    def preview_name(attrs)
      attrs[:filename].presence ||
        current_user.nodes.find_by(node_id: attrs[:node_id])&.name ||
        attrs[:node_id]
    end

    # 422 rather than repointing the live row at content the library has moved past: that would
    # replace the current render with a historical one, and on share/s3 the old bytes do not exist.
    # The error names the version to ask for.
    #
    # Only when the port can tell. A node it cannot resolve (not synced, deleted, an unmounted share)
    # gives no basis to refuse, so the request falls through.
    def refuse_stale_version!(attrs)
      return false if attrs[:version_id].blank?

      current = FileLayer.current.stat(current_user, node_id: attrs[:node_id])&.content_token
      return false if current.blank? || current == attrs[:version_id]

      render json: { error: "stale_version", current_version_id: current },
             status: :unprocessable_entity
      true
    rescue FileLayer::NotFound, FileLayer::FetchError
      false
    end

    def preview_params
      params.require(:preview).permit(:node_id, :version_id, :kind, :filename)
    end

    # The client's contract: `url` is null unless the status is `ready`. `wire_status` maps the
    # row's states onto that wire: a picture mid-rebuild is `ready` (an older build of the same
    # content), a measured kind mid-rebuild is `pending` (its old payload is wrong), and `rebuilding`
    # itself never reaches the wire; adding a value needs the client's agreement. A `ready` row whose
    # asset is gone still answers `ready` with `url: null`, so a client must keep its retry path.
    def preview_json(p)
      {
        id: p.id, node_id: p.node_id, version_id: p.version_id, kind: p.kind,
        status: p.wire_status, error: p.error, width: p.width, height: p.height,
        url: (url_for(p.asset) if p.servable?),
        created_at: p.created_at, updated_at: p.updated_at
      }
    end
  end
end
