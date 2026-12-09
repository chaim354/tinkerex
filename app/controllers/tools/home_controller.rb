module Tools
  # The /tools gallery, an app launcher for the registered addons.
  class HomeController < BaseController
    # The gallery's sections in page order, keyed by the manifest `category` Registry normalised (nil
    # for anything else). "Other" holds the uncategorised, which includes every bundle published
    # before the key existed, so it is a real section and comes last. Each description speaks of the
    # category, never a tool in it, because a manifest chooses its own category.
    SECTIONS = [
      [ "Make a file", "generate", "Set a few measurements and get a new file, saved to your library." ],
      [ "Look inside a file", "inspect", "Open a file you already have and see what is in it." ],
      [ "Calculate and look up", "reference", "Calculators and reference tables for the shop." ],
      [ "Other", nil, "Tools that do not say which kind they are." ]
    ].freeze

    # Built-in tools sit in the same sections, under the category a manifest would give them, first in
    # their section. Each key names its card's partial (tools/home/_<key>_card). Every key in
    # ToolPins::BUILT_IN must appear here once (home_controller_test.rb), or a built-in tool would
    # have a pin and no card.
    BUILT_IN = {
      "inspect" => [ ToolPins::MATERIAL ],
      "reference" => [ ToolPins::CALCULATOR ]
    }.freeze

    def index
      @addons = Addons::Registry.all
      # An empty section is dropped: a heading over nothing reads as a tool that failed to load.
      # Each addon lands in exactly one section.
      @sections = SECTIONS.filter_map do |heading, category, description|
        built_ins = BUILT_IN.fetch(category, [])
        addons = @addons.select { |addon| addon.category == category }
        [ heading, description, built_ins, addons ] if built_ins.any? || addons.any?
      end
      # Registry.all returns [] both with no source configured and with a configured source that is
      # empty or unreachable. Asking the source is what lets the page tell those apart
      # (docs/invariants/addons.md).
      @addon_source_configured = Addons::Source.configured?
      # Why a tool never appeared, in local environments only: there the bundle's author is reading;
      # in production the maker can act on none of it, and the log line suffices.
      @addon_problems = Rails.env.local? ? Addons::Registry.problems : []
    end
  end
end
