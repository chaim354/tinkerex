module Public
  module Files
    # GET /u/:handle/:slug/files/:id/view — a published project's file PAGE, with the same viewers
    # the maker gets. What it shows, and why it shows nothing a visitor cannot do: Public::Files::ViewState.
    class ViewsController < Public::BaseController
      include ViewState

      def show
        load_view_state
      end
    end
  end
end
