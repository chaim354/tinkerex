module Tools
  # GET /tools/open_with?file=<id>: a file page's "Open in <tool>" buttons, for their lazy frame. One
  # link per available addon whose manifest `opens` names the file's extension.
  class OpenWithMenusController < BaseController
    include AvailableAddons

    # A frame and not part of the file page's render, because listing tools reads the addon registry
    # over HTTP and the file page must never depend on it: an addon-source outage would slow every
    # file page. For the same reason it stays out of the per-row right-click menu on the Files index.
    #
    # Empty, never an error, for every miss: `?file=` is a hint, a String only (an Array would be an
    # IN lookup), a live file of this user's with an extension a tool opens. The frame is on every
    # file page, so a miss must cost nothing visible. Leaving greyed tools off is cosmetic; their
    # pages still answer by URL (docs/invariants/addons.md).
    def show
      @file = params[:file].is_a?(String) ? current_user.nodes.present.find_by(node_id: params[:file], kind: "file") : nil
      extension = @file && File.extname(@file.name).downcase
      @addons = extension.present? ? available_addons.select { |addon| addon.opens.include?(extension) } : []
      render layout: false
    end
  end
end
