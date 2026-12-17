# One user's shelves. Three reads, and only the settings page's may write.
module Shelf::Catalog
  # Where an extension with no rule files (Project::Folders.folder_for). No seeded rule
  # names it -- no extension carries the `other` role -- so it is added here by name.
  FALLBACK = "other".freeze

  # What a project page needs to know about one folder name.
  Entry = Data.define(:view, :group, :group_position)

  module_function

  # The settings page's read: a shelf row for every folder a filing rule names, plus `other`, made
  # on the way in. That keeps shelves and rules from drifting apart (a rule moved to a new folder
  # simply gains its shelf here), and is why there is no second seed list: FilingRule::Lookup.seed!
  # is the seed. Positions follow the seed's folder order; a custom folder lands after.
  def ensure!(user)
    FilingRule::Lookup.seed!(user)
    wanted = (user.filing_rules.distinct.pluck(:folder) + [ FALLBACK ]).uniq
    missing = wanted - user.shelves.pluck(:name)
    return if missing.empty?

    seed_order = Project::Folders::ROLE_FOLDERS.values.uniq
    start = (user.shelves.maximum(:position) || -1) + 1
    now = Time.current
    rows = missing.sort_by { |n| [ seed_order.index(n) || seed_order.size, n ] }
                  .each_with_index.map do |name, i|
      { user_id: user.id, name:, position: start + i, created_at: now, updated_at: now }
    end
    # ON CONFLICT DO NOTHING: two first visits at once both land the same names.
    Shelf.insert_all(rows)
  end

  # The settings hub's count, without writing: how many cards the Shelves page will show. Rows are
  # made on that page's first visit, so counting rows alone would read "0 shelves" until then. This
  # is #ensure!'s own arithmetic, read rather than written; two plucks.
  def count_for(user)
    names = user.shelves.pluck(:name) | user.filing_rules.distinct.pluck(:folder)
    # Nothing at all: the first visit seeds the default set, which is one shelf per seed folder.
    return Project::Folders::ROLE_FOLDERS.values.uniq.size if names.empty?

    (names | [ FALLBACK ]).size
  end

  # The project page's read: folder name => Entry, one query, and no write; a GET of a project must
  # not mint rows. A folder with no shelf row is simply automatic.
  def by_name(user)
    user.shelves.left_joins(:shelf_group)
        .pluck("shelves.name", "shelves.default_view",
               "shelf_groups.name", "shelf_groups.position")
        .to_h { |name, view, group, pos| [ name, Entry.new(view:, group:, group_position: pos) ] }
  end
end
