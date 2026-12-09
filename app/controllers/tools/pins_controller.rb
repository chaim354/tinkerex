module Tools
  # Pinning a tool to the sidebar, from the right-click menu on its card or its pinned link
  # (toolmenu_controller.js). The list lives on the user (ToolPins) so it follows the maker to every
  # device; the rail's collapse state is a per-browser cookie because it is about the screen.
  #
  # Not a Tools::BaseController: that base is for addon doors that write into the library.
  class PinsController < ApplicationController
    # Pinning asks the registry whether the tool is real and available here, and copies its title,
    # because the rail may not ask later (ToolPins). A built-in tool asks nothing.
    def create
      key = params[:key].to_s
      title = pinnable_title(key)
      return redirect_back_or_to(tools_path, alert: "That tool can't be pinned here.") if title.nil?

      current_user.tool_pins.pin!(key, title: ToolPins::BUILT_IN.key?(key) ? nil : title)
      redirect_back_or_to tools_path, notice: "Pinned #{title} to the sidebar."
    end

    # Unpinning never reads the registry, so a pin whose addon is gone, or whose source is down, can
    # still be removed. Unpinning what is not pinned is a quiet no-op.
    def destroy
      key = params[:key].to_s
      label = current_user.tool_pins.find(key)&.label || "the tool"
      current_user.tool_pins.unpin!(key)
      redirect_back_or_to tools_path, notice: "Unpinned #{label} from the sidebar."
    end

    private

    def pinnable_title(key)
      return ToolPins::BUILT_IN[key] if ToolPins::BUILT_IN.key?(key)

      addon = Addons::Registry.find(key)
      addon.title if addon&.available?
    end
  end
end
