# Which project a thing in the library sits in, for a gallery grouped by project. Shared by the 3D
# models view and the Laser, CNC and Design places so the two cannot disagree about which project
# owns a folder.
#
# A thing's project is the nearest folder at or above it that a project claims
# (`folder_node_id`). Archived projects still claim their folder, so what sits under one stays
# grouped under it rather than reading as loose.
#
# Constant query count: `claims` is one query, and the walk is in memory over the
# Library::Tree the caller already built.
module Project::Groups
  module_function

  # folder_node_id => project, for every project that claims a folder. One query.
  def claims(user) = user.projects.where.not(folder_node_id: nil).index_by(&:folder_node_id)

  # How the projects are ordered. `:name` is A to Z. `:listed` is the order the items were handed
  # in: each project sits where its first item does, so the page's own sort decides.
  ORDERS = %i[name listed].freeze

  # [[project, items], ...] in display order: the projects in `order`, then the items in no project
  # (project nil) last under either order, so the loose things never split the projects. Each group
  # keeps the items in the order they were handed in, so the page's own sort holds inside every
  # group. The block answers the dir an item sits in.
  def by_folder(items, projects:, tree:, order: :name)
    raise ArgumentError, "unknown group order #{order.inspect}" unless ORDERS.include?(order)

    # `group_by` keeps each key where it first appeared, which is what `:listed` reads.
    by_project = items.group_by do |item|
      dir = yield(item)
      # No folder, the library root, and an unresolvable chain (a tombstoned or missing ancestor)
      # all answer nil: the item is simply in no project.
      dir && tree.ancestors_of(dir)&.compact&.lazy&.filter_map { |id| projects[id] }&.first
    end

    grouped = by_project.keys.compact
    grouped = grouped.sort_by { |p| [ p.name.downcase, p.id ] } if order == :name
    grouped << nil if by_project.key?(nil)
    grouped.map { |project| [ project, by_project[project] ] }
  end
end
