module Public
  module Files
    class EmbedsController < Public::BaseController
      include ViewState

      # GET /u/:handle/:slug/files/:id/embed — Views#show's PREVIEW AREA ALONE, in the bare `embed` layout
      # (2026-11-19, embedded files): what a published project's File block frames. The same state, the
      # same permission and the same chain (public/files/_viewer), so the block shows a visitor exactly
      # what the file's public page shows and nothing it would refuse. An unpermitted or missing file is
      # the same 404 Views#show answers, as a frame of nothing rather than a redirect.
      def show
        load_view_state
        render layout: "embed"
      end
    end
  end
end
