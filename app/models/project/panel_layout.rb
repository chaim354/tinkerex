# How a project's panels are arranged: which panels its page renders and in what order
# (#layout_for). With no layout saved, a page shows Project::PANELS in order, nothing hidden; the
# maker's overrides are layered on top.
#
# #layout_for is total: `panels` is a JSON column nothing validates on the way in, and an unknown
# key would reach `render "projects/#{key}"` as a MissingPartial, a 500 on the maker's own page.
# Filtering on the read cannot be bypassed by the v1 API, a console or a migration; a write-time
# validation could.
#
# A panel is a fixed key or a folder. The vocabulary is Project::PANELS plus `folder:<node_id>` for
# the project's current depth-one folders (the caller's `folders:`, from
# Project::FolderListing#panel_folders).
#
#   * Totality is against the folders that exist now, which is why it is computed on the way out:
#     a key naming a folder that was deleted or nested deeper drops out of every map, and the
#     folder falls back to the default arrangement.
#   * A folder the stored order does not name lands right after `attachments`, in disk order,
#     never appended after the stored keys: Files is the folder's root, so its subfolders read
#     next.
#   * A folder is hideable; `ALWAYS` is not. Hiding a folder panel arranges the maker's own page
#     only: which folders a visitor sees, and which go in the bundle, is
#     Project#hidden_folder_ids (Project::Publication#visible_panels), never this.
#   * `views`, `widths`, `titles` and `intros` are per panel. A key outside the vocabulary or a
#     value outside its set is dropped, never raised on. #view_for falls back to the folder's
#     shelf default, then .default_view.
#
# `folders:` defaults to `[]`, so a caller with no listing gets the fixed-key layout.
module Project::PanelLayout
  # The panels no override may hide: `attachments` is the folder, which is the truth, and `photos`
  # omits itself when empty, so hiding it could only be invisible or wrong.
  ALWAYS = %w[attachments photos].freeze
  # `readme` is deliberately not in ALWAYS: a maker with no README may not want the
  # Write-a-README door on every visit, and the layout editor brings the panel back.

  # --- the layout -----------------------------------------------------------------------------

  # `folder:<node_id>`: a panel that is one of the project folder's own subfolders. Keyed by node
  # id, not path: a path breaks on every rename and, on chunk_remote, every move. On share and s3
  # a renamed directory still gets a new node id (the scan pairs files, not dirs), so its
  # placement, view and hidden state reset to defaults; totality makes that a reset, not a stale
  # key. Project#hidden_folder_ids holds node ids too, so the same rename brings a folder the maker
  # had left off the public page back onto it and into the bundle until they tick it again.
  FOLDER_PREFIX = "folder:".freeze

  # `tab:<key>`: a separator in the flat order. Twelve hex characters minted on Save, with no row:
  # the key's presence in the stored order is the tab, and its name is its `titles` entry. A tab
  # has no width, view or intro and cannot be hidden. A browser placeholder (`tab:new-1`) or a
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
  # stored order carries; `hidden` is a subset of it with ALWAYS removed. `views`, `widths`,
  # `titles` and `intros` hold only vocabulary keys with valid values. `repo_ids` are the folder
  # node ids that are working trees. `visible` is what the loop renders.
  #
  # A tab key is in `order` and `titles` (its name) and in no other map: a hidden or half-width
  # tab is not a page anything could render, so a stray entry is dropped.
  #
  # `shelf_views` and `shelf_groups` are the folders' shelves, keyed by folder key. Neither is the
  # maker's choice for this project, so neither is in `views`; #view_for asks `views` first.
  #
  # `root_repo` is whether the project's folder is itself a working tree, so Files keeps the full
  # width its repository card needs. `stacks` is Project#stacking?, one answer for the whole page.
  Layout = Data.define(:order, :hidden, :views, :widths, :titles, :intros, :repo_ids,
                       :shelf_views, :shelf_groups, :root_repo, :stacks) do
    # Shelves, the root repository and stacking are optional: a caller with none of them gets the
    # shipped defaults.
    def initialize(shelf_views: {}, shelf_groups: {}, root_repo: false, stacks: true, **rest) =
      super(shelf_views:, shelf_groups:, root_repo:, stacks:, **rest)

    # Does this panel draw its versions as stacks? Every panel that can, when the project stacks.
    def stacked?(key) = Project::PanelLayout.stacks?(key) && stacks

    def visible = order - hidden
    # `to_s` like `folder?` and `view_for` below, so a Symbol asks the same question a String does.
    def visible?(key) = order.include?(key.to_s) && !hidden.include?(key.to_s)
    def hidden?(key) = hidden.include?(key.to_s)
    def folder?(key) = key.to_s.start_with?(FOLDER_PREFIX)
    def folder_id(key) = key.to_s.delete_prefix(FOLDER_PREFIX)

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

    # The project's choice, then the shelf's default, then the automatic default. The `folder?`
    # guard matters: without it a fixed key would be looked up among node ids.
    def view_for(key)
      views[key.to_s] || shelf_views[key.to_s] ||
        Project::PanelLayout.default_view(key.to_s, repo: folder?(key) && repo_ids.include?(folder_id(key)))
    end

    # The name of the group the folder's shelf is in; nil for an ungrouped shelf, a folder no
    # shelf names, and every non-folder key.
    def shelf_group_for(key) = shelf_groups[key.to_s]

    # The width is data, not a stylesheet rule: both pages render `panel--<width>` from this, so a
    # layout can carry widths and be shared as YAML.
    def width_for(key) = widths[key.to_s] || Project::PanelLayout.default_width(key, repo: holds_repo?(key))

    # Does this panel hold a repository? A folder key asks `repo_ids` (behind the same `folder?`
    # guard as #view_for); Files asks `root_repo`.
    def holds_repo?(key)
      k = key.to_s
      folder?(k) ? repo_ids.include?(folder_id(k)) : (k == "attachments" && root_repo)
    end

    # The caller supplies the default because only it knows it (PANEL_LABELS, or the folder's
    # name); this struct holds node ids, never names.
    def title_for(key, default) = titles[key.to_s] || default

    def intro_for(key) = intros[key.to_s]
  end

  # The panel key for a subfolder. The one place the prefix is spelled besides
  # Layout#folder?/#folder_id, so callers cannot disagree about it.
  def self.folder_key(node_id) = "#{FOLDER_PREFIX}#{node_id}"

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

  # Which panels draw version stacks: exactly the ones that offer views (Files and every folder
  # panel).
  def self.stacks?(key) = offered_views(key).any?

  # Which views a panel offers. The toggles render this and the door validates against it, so a
  # request cannot store a view no button could show. Files has no Dir of its own for the browser,
  # so it offers tiles and list; a folder offers all three; a fixed panel none.
  def self.offered_views(key)
    k = key.to_s
    return Project::VIEWS if k.start_with?(FOLDER_PREFIX)
    k == "attachments" ? %w[tiles list] : []
  end

  # The view a panel opens in when nobody chose: the browser for a working tree, tiles otherwise.
  # `_key` is taken so a per-key default would change only this method.
  def self.default_view(_key, repo:) = repo ? "browser" : "tiles"

  WIDTHS = %w[full half].freeze
  TITLE_MAX = 60
  INTRO_MAX = 200
  # Every panel is half a column by default, with two exceptions that stay full: a README (a
  # table in it is unreadable at half width), and a panel holding a repository (its card and the
  # Finder browser are unusable at half). A stored width still wins, and a layout Save writes
  # every panel's width.
  FULL_BY_DEFAULT = %w[readme].freeze

  def self.default_width(key, repo: false)
    k = key.to_s
    # A tab has no width at all: it is not a grid cell, so a caller rendering
    # `panel--#{width_for(key)}` must not get a class.
    return nil if k.start_with?(TAB_PREFIX)

    repo || FULL_BY_DEFAULT.include?(k) ? "full" : "half"
  end

  # The stored `hidden` list is the maker's answer; with none stored, nothing is hidden.
  #
  # A panel the stored order does not name keeps its default place, never dropped, or a new panel
  # would be invisible to every project that ever saved a layout. A fixed key lands in the
  # Project::PANELS tail; a folder key is spliced after `attachments` (#stored_order).
  def self.layout_for(overrides:, folders: [], root_repo: false, stacks: true)
    over = overrides.is_a?(Hash) ? overrides : {}
    folder_keys = Array(folders).map { |id, _repo| folder_key(id) }
    repo_ids = Array(folders).filter_map { |id, repo| id.to_s if repo }
    # Shelf defaults: a view only from VIEWS (the same totality as stored views), and the group's
    # name for the headings.
    shelf_views = Array(folders).filter_map do |id, _repo, shelf|
      [ folder_key(id), shelf.view ] if shelf&.view && Project::VIEWS.include?(shelf.view)
    end.to_h
    shelf_groups = Array(folders).filter_map { |id, _repo, shelf| [ folder_key(id), shelf.group ] if shelf&.group }.to_h
    # A tab is vocabulary because the order says so. `panel_vocabulary` excludes tabs, for the maps
    # that do not apply to one.
    tab_keys = tab_keys_in(over["order"])
    vocabulary = Project::PANELS + folder_keys + tab_keys
    panel_vocabulary = vocabulary - tab_keys

    order = stored_order(known(over["order"], vocabulary), folder_keys) + default_order(folder_keys)
    hidden = known(over["hidden"], panel_vocabulary) - ALWAYS
    ordered = order & vocabulary
    Layout.new(order: ordered, hidden:, views: stored_views(over["views"], panel_vocabulary),
               widths: stored_widths(over["widths"], panel_vocabulary),
               titles: stored_text(over["titles"], vocabulary, TITLE_MAX),
               intros: stored_text(over["intros"], panel_vocabulary, INTRO_MAX),
               repo_ids:, shelf_views:, shelf_groups:, root_repo: root_repo == true,
               stacks: stacks != false)
  end

  # `Array#&` filters, dedups and keeps the receiver's order in one operation, which is what makes
  # the read total. The vocabulary is an argument because it changes per project and page view.
  def self.known(list, vocabulary) = Array(list).map(&:to_s) & vocabulary

  # The saved order, with any folder it does not name spliced in after `attachments`; appending
  # would put a new folder last on the page. A stored order with no `attachments` splices nothing
  # and #default_order places the folders.
  def self.stored_order(stored, folder_keys)
    unnamed = folder_keys - stored
    return stored if unnamed.empty?

    stored.flat_map { |key| key == "attachments" ? [ key, *unnamed ] : [ key ] }
  end

  def self.default_order(folder_keys)
    Project::PANELS.flat_map { |key| key == "attachments" ? [ key, *folder_keys ] : [ key ] }
  end

  # Stringified on both sides: the column is JSON, so a symbol key or a non-string value is what
  # a console write or an older serializer hands back, and `"tiles" != :tiles` would drop a view
  # the maker really chose.
  def self.stored_views(raw, vocabulary)
    return {} unless raw.is_a?(Hash)

    raw.to_h { |key, view| [ key.to_s, view.to_s ] }
       .select { |key, view| vocabulary.include?(key) && Project::VIEWS.include?(view) }
  end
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
  private_class_method :known, :stored_order, :default_order, :stored_views, :stored_widths, :stored_text
end
