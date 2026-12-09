module Public
  module Files
    class EmbedsController < Public::BaseController
      include ViewState

      # GET /u/:handle/:slug/files/:id/embed: Views#show's preview area alone, in the bare `embed`
      # layout, for a published project's File block. The same state, permission and viewer chain, so
      # the block shows exactly what the file's public page shows. An unpermitted or missing file is
      # the same 404, as a frame of nothing rather than a redirect.
      def show
        load_view_state
        render layout: "embed"
      end
    end
  end
end
