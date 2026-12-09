module Tools
  # GET /tools/new_menu: the New ▾ menu's tool entries, for its lazy frame.
  class NewMenusController < BaseController
    include AvailableAddons

    # Available tools only (an unavailable one would open an apology), and only tools that make
    # something, since New ▾ makes a thing in the folder it was opened from. `nil` counts as
    # `generate` because every bundle published before `category` existed is a generator, and the
    # key's absence must change nothing.
    def show
      @addons = available_addons.select { |addon| [ nil, "generate" ].include?(addon.category) }
      # The folder the menu was opened from, echoed into each tool link as `?in=`. The tool page
      # validates it, so a bad value costs only a link to the tool's own default.
      @in = params[:in].presence if params[:in].is_a?(String)
      render layout: false
    end
  end
end
