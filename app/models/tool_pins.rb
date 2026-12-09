# The tools pinned to the sidebar (built-ins and addons), in the order the maker pinned them.
#
# Held in `users.pinned_tools`, a JSON list, with an addon's title copied in at pin time, because
# the layout never reads the addon registry (docs/invariants/addons.md; new_menu_test.rb counts
# it): a registry outage must cost a page nothing. So a renamed addon shows its old title until
# re-pinned, and a pinned addon no longer served stays until unpinned; unpinning reads only this
# list, so it always can.
#
# Read defensively: a hand-edited or junk entry is skipped rather than raised on in the layout.
class ToolPins
  include Enumerable

  CALCULATOR = "calculator".freeze
  MATERIAL = "material".freeze

  # The built-in tools and their names. A built-in's name lives here, not in the row;
  # Addons::Registry::RESERVED_KEYS keeps an addon off these keys.
  BUILT_IN = { CALCULATOR => "Calculator", MATERIAL => "Material estimate" }.freeze

  Pin = Data.define(:key, :title) do
    def calculator? = key == CALCULATOR
    def material? = key == MATERIAL
    def built_in? = BUILT_IN.key?(key)

    # What the rail and the menus call it. An addon falls back to its key only if its copied title
    # was lost.
    def label = BUILT_IN[key] || title.presence || key
  end

  def initialize(user)
    @user = user
  end

  def each(&) = pins.each(&)

  def pinned?(key) = pins.any? { |pin| pin.key == key.to_s }

  def find(key) = pins.find { |pin| pin.key == key.to_s }

  # Appends, so the rail keeps the order things were pinned in. Pinning what is already pinned
  # changes nothing (a double click, or two tabs).
  def pin!(key, title: nil)
    return if pinned?(key)

    write(pins.map { |pin| entry(pin) } + [ entry(Pin.new(key: key.to_s, title:)) ])
  end

  def unpin!(key) = write(pins.reject { |pin| pin.key == key.to_s }.map { |pin| entry(pin) })

  private

  def pins
    @pins ||= Array(@user.pinned_tools).filter_map do |raw|
      next unless raw.is_a?(Hash) && raw["key"].is_a?(String) && raw["key"].present?

      Pin.new(key: raw["key"], title: raw["title"].is_a?(String) ? raw["title"] : nil)
    end.uniq(&:key)
  end

  def entry(pin) = { "key" => pin.key, "title" => pin.title }.compact

  # `update_column`, not `update!`: a display preference must not be refused by unrelated
  # validations (an old handle now in RESERVED_HANDLES would fail every pin with a 500).
  def write(entries)
    @user.update_column(:pinned_tools, entries)
    @pins = nil
  end
end
