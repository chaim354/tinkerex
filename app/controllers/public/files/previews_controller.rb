module Public
  module Files
    class PreviewsController < Public::BaseController
      # Sets ActiveStorage::Current.url_options from the request, which `blob.url` needs for the Disk
      # service. A public controller stands on ActionController::Base (§14d), so it cannot inherit
      # this from Active Storage's own controllers.
      include ActiveStorage::SetCurrent

      # GET /u/:handle/:slug/files/:id/preview/:kind: a file's thumbnail or Measure payload. The same
      # permission as the bytes (`deliverable!`), then a redirect to a service URL that expires, so a
      # project gone private stops serving. Never hand out a non-expiring signed blob URL here.
      #
      # `current_preview` is the same current-content, current-build rule the page rendered from. A
      # row with nothing to serve is a 404, indistinguishable from an unpermitted node.
      #
      # `servable?` asks per kind: a thumbnail is a picture, served while `showable?` (an older build
      # of this content stays up through a rebuild); a Measure payload is data, served only while
      # `current_build?`, because an older build's is wrong (§14h). The v1 API uses the same predicate.
      def show
        pub = public_project!
        node = pub.deliverable!(params[:id])
        token = FileLayer.current.stat(pub.owner, node_id: node.node_id)&.content_token
        row = token && Previews::Enqueue.current_preview(user: pub.owner, node_id: node.node_id,
                                                                name: node.name, version_id: token,
                                                                kind: params[:kind])
        raise ActiveRecord::RecordNotFound unless row&.servable?

        # A thumbnail's redirect may be privately cached for a minute, which must stay shorter than
        # `service_urls_expire_in` so a cached redirect never outlives the URL it names. `private`:
        # a shared cache keeping redirects is a decision to make deliberately.
        #
        # None for the Measure payload: its URL is the same for every build, so a cached 302 would
        # serve an older, wrong payload after a rebuild or re-save.
        row.measured? ? no_store : expires_in(1.minute)
        redirect_to row.asset.url, allow_other_host: true
      end
    end
  end
end
