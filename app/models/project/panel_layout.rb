# How a project's panels are arranged: which panels its page renders and in what order
# (#layout_for). With no layout saved, a page shows Project::PANELS in order, nothing hidden; the
# maker's overrides are layered on top.
#
# #layout_for is total: `panels` is a JSON column nothing validates on the way in, and an unknown
# key would reach `render "projects/#{key}"` as a MissingPartial, a 500 on the maker's own page.
# Filtering on the read cannot be bypassed by the v1 API, a console or a migration; a write-time
# validation could.
#
# The vocabulary is Project::PANELS plus the tab keys the stored order carries. A folder is a row
# of the Files section, never a panel: a stored key naming one (from before folders left the
# layout) is outside the vocabulary and dropped on the read like any unknown key.
#
#   * `ALWAYS` cannot be hidden.
#   * `widths`, `titles` and `intros` are per panel. A key outside the vocabulary or a value
#     outside its set is dropped, never raised on. Any other top-level key in the column is
#     ignored the same way, and the next Save writes the column without it.
module Project::PanelLayout
  # The panel no override may hide: `attachments` is the folder, which is the truth.
  ALWAYS = %w[attachments].freeze
  # `readme` is deliberately not in ALWAYS: a maker with no README may not want the
  # Write-a-README door on every visit, and the layout editor brings the panel back.

  # --- the layout -----------------------------------------------------------------------------

  # `tab:<key>`: a separator in the flat order. Twelve hex characters minted on Save, with no row:
  # the key's presence in the stored order is the tab, and its name is its `titles` entry. A tab
  # has no width or intro and cannot be hidden. A browser placeholder (`tab:new-1`) or a
  # truncated key never matches TAB_KEY, so it is never vocabulary.
  TAB_PREFIX = "tab:".freeze
  TAB_KEY = /\Atab:[0-9a-f]{12}\z/
  TAB_CAP = 8
  TAB_NAME_MAX = 30
  TAB_FALLBACK_NAME = "Tab".freeze
  NEW_TAB_KEY = /\Atab:new-\d+\z/

  # What the pages render from: the keys before the first tab, then one Tab per separator with the
  # keys up to the next one.
  Tab = Data.define(:key, :name, :slug, :keys)
  Groups = Data.define(:top, :tabs)

  # One project page's panel list. `order` is a permutation of the vocabulary plus the tab keys the
  # stored order carries; `hidden` is a subset of it with ALWAYS removed. `widths`, `titles` and
  # `intros` hold only vocabulary keys with valid values. `visible` is what the loop renders.
  #
  # A tab key is in `order` and `titles` (its name) and in no other map: a hidden or half-width
  # tab is not a page anything could render, so a stray entry is dropped.
  Layout = Data.define(:order, :hidden, :widths, :titles, :intros) do
    def visible = order - hidden
    # `to_s` like `width_for` below, so a Symbol asks the same question a String does.
    def visible?(key) = order.include?(key.to_s) && !hidden.include?(key.to_s)
    def hidden?(key) = hidden.include?(key.to_s)

    def tab?(key) = key.to_s.start_with?(TAB_PREFIX)
    def tabs = order.select { |k| tab?(k) }
    # Total: a tab key with no title reads as "Tab", never nil in a heading.
    def tab_name_for(key) = titles[key.to_s] || TAB_FALLBACK_NAME

    # The one grouping reader for the maker's page and the visitor's. `keys` is `visible` for a
    # page and `order` for every group, hidden panels included. Slugs come from .tab_slugs.
    def groups(keys = visible)
      top, found = [], []
      keys.each do |k|
        if tab?(k) then found << [ k, [] ]
        elsif found.empty? then top << k
        else found.last.last << k
        end
      end
      names = found.map { |k, _| tab_name_for(k) }
      slugs = Project::PanelLayout.tab_slugs(found.map(&:first), names)
      Groups.new(top:, tabs: found.each_with_index.map { |(k, ks), i| Tab.new(key: k, name: names[i], slug: slugs[i], keys: ks) })
    end

    # The width is data, not a stylesheet rule: both pages render `panel--<width>` from this, so a
    # layout can carry widths and be shared as YAML.
    def width_for(key) = widths[key.to_s] || Project::PanelLayout.default_width(key)

    # The caller supplies the default (PANEL_LABELS) so this struct holds no names.
    def title_for(key, default) = titles[key.to_s] || default

    def intro_for(key) = intros[key.to_s]
  end

  def self.tab_key(key) = "#{TAB_PREFIX}#{key}"
  def self.new_tab_key = SecureRandom.hex(6)

  # The tab keys a stored order carries, in order, deduplicated, and capped here so the read is
  # total: a ninth tab key is not vocabulary, so its panels join the group before it.
  def self.tab_keys_in(list) = Array(list).map(&:to_s).select { |k| k.match?(TAB_KEY) }.uniq.first(TAB_CAP)

  # A tab's place in a URL: `#tab-<slug>`, the parameterized name. A name that parameterizes to
  # nothing, or names that collide, fall back to the key, for every colliding tab: which one kept
  # the pretty slug would be order-dependent and flip on an unrelated rename.
  def self.tab_slugs(keys, names)
    base = names.map { |n| n.to_s.parameterize }
    keys.each_with_index.map do |key, i|
      s = base[i]
      s.empty? || base.count(s) > 1 ? key.to_s.delete_prefix(TAB_PREFIX) : s
    end
  end

  WIDTHS = %w[full half].freeze
  TITLE_MAX = 60
  INTRO_MAX = 200
  # Every panel is half a column by default, with two exceptions that stay full: the README (a
  # table in it is unreadable at half width) and Files, which holds every folder of the project. A
  # stored width still wins, and a layout Save writes every panel's width.
  FULL_BY_DEFAULT = %w[readme attachments].freeze

  def self.default_width(key)
    k = key.to_s
    # A tab has no width at all: it is not a grid cell, so a caller rendering
    # `panel--#{width_for(key)}` must not get a class.
    return nil if k.start_with?(TAB_PREFIX)

    FULL_BY_DEFAULT.include?(k) ? "full" : "half"
  end

  # The stored `hidden` list is the maker's answer; with none stored, nothing is hidden.
  #
  # A panel the stored order does not name keeps its default place in the Project::PANELS tail,
  # never dropped, or a new panel would be invisible to every project that ever saved a layout.
  def self.layout_for(overrides:)
    over = overrides.is_a?(Hash) ? overrides : {}
    # A tab is vocabulary because the order says so. `panel_vocabulary` excludes tabs, for the maps
    # that do not apply to one.
    tab_keys = tab_keys_in(over["order"])
    vocabulary = Project::PANELS + tab_keys
    panel_vocabulary = Project::PANELS

    order = known(over["order"], vocabulary) + Project::PANELS
    hidden = known(over["hidden"], panel_vocabulary) - ALWAYS
    Layout.new(order: order & vocabulary, hidden:,
               widths: stored_widths(over["widths"], panel_vocabulary),
               titles: stored_text(over["titles"], vocabulary, TITLE_MAX),
               intros: stored_text(over["intros"], panel_vocabulary, INTRO_MAX))
  end

  # `Array#&` filters, dedups and keeps the receiver's order in one operation, which is what makes
  # the read total. The vocabulary is an argument because it changes with the tabs a layout holds.
  def self.known(list, vocabulary) = Array(list).map(&:to_s) & vocabulary

  # Stringified on both sides: the column is JSON, so a symbol key or a non-string value is what
  # a console write or an older serializer hands back, and `"full" != :full` would drop a width
  # the maker really chose.
  def self.stored_widths(raw, vocabulary)
    return {} unless raw.is_a?(Hash)

    raw.to_h { |key, width| [ key.to_s, width.to_s ] }
       .select { |key, width| vocabulary.include?(key) && WIDTHS.include?(width) }
  end

  # Plain text, one line, capped, and total on the way out: an over-long write renders truncated,
  # never as an error. Whitespace collapses, and a blank string is absent rather than an empty
  # heading.
  def self.stored_text(raw, vocabulary, max)
    return {} unless raw.is_a?(Hash)

    raw.filter_map do |key, text|
      k = key.to_s
      t = text.to_s.gsub(/\s+/, " ").strip
      [ k, t[0, max] ] if vocabulary.include?(k) && !t.empty?
    end.to_h
  end
  private_class_method :known, :stored_widths, :stored_text
end
