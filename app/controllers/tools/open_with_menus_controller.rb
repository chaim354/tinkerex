module Tools
  # GET /tools/open_with?file=<id> — a file page's "Open in <tool>" buttons, for their lazy frame.
  class OpenWithMenusController < BaseController
    include AvailableAddons

    # GET /tools/open_with?file=<id> — the file page's "Open in <tool>" buttons (host level 4), for
    # the lazy frame files/show.html.erb points at this: one link per AVAILABLE addon whose manifest
    # `opens` names the file's extension, each carrying the file as the tool's `?file=` hint.
    #
    # THE FRAME IS WHY THIS IS AN ENDPOINT AND NOT PART OF THE FILE PAGE'S RENDER. Listing tools
    # means reading the addon registry — a manifest fetch over HTTP behind a 5-minute cache — and the
    # file page must never depend on it: on an addon-source outage that is a slow file page for a
    # maker who has never opened /tools, the cost `Maker::AddonOrigin` is built to avoid (it consults
    # the registry only when a node query found addon output). A frame the page merely points at
    # costs the page nothing, and `loading="lazy"` costs the maker nothing until the buttons are in
    # view. The same argument keeps this OUT of the right-click file menu, which is built per row on
    # the Files index — there it would be a registry read on every Files render.
    #
    # EMPTY, NEVER AN ERROR, FOR EVERY MISS. `?file=` is a hint here exactly as it is on the tool
    # page (Tools::AddonsController#launch_file): a String only (an Array is an IN lookup that
    # resolves to a file nobody named), a live FILE of this user's, with an extension, that at least
    # one available tool opens — anything else renders the frame with nothing in it. The frame is
    # drawn on every file page, so a miss has to cost nothing the page can see.
    #
    # `available?` IS COSMETIC EVERYWHERE ELSE AND COSMETIC HERE: a greyed tool is left off the list
    # because its link would open an apology, not because the omission guards anything — its page
    # still answers by URL (docs/invariants/addons.md).
    def show
      @file = params[:file].is_a?(String) ? current_user.nodes.present.find_by(node_id: params[:file], kind: "file") : nil
      extension = @file && File.extname(@file.name).downcase
      @addons = extension.present? ? available_addons.select { |addon| addon.opens.include?(extension) } : []
      render layout: false
    end
  end
end
