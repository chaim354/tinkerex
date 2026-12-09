module Maker
  # WHICH PROJECT A THING IN THE LIBRARY SITS IN, FOR A GALLERY GROUPED BY PROJECT. Two readers: the
  # 3D models view (Maker::ModelProjects, which says where a MODEL sits) and the Laser, CNC and
  # Design places (Files::PlacesController, where a FILE sits in its parent folder). Extracted from
  # ModelProjects on 2026-12-08 so the two pages cannot disagree about which project owns a folder.
  #
  # A THING'S PROJECT IS THE NEAREST FOLDER AT-OR-ABOVE IT THAT A PROJECT CLAIMS (`folder_node_id`),
  # the reading Tools::AddonsController#owning_project_folder already gives a save destination.
  # Archived projects still claim their folder (docs/invariants/model-intake.md), so what sits under
  # one stays grouped under it rather than reading as loose.
  #
  # CONSTANT IN QUERY COUNT: `claims` is one query, and the walk is in memory over a
  # Maker::LibraryTree the caller already built (one pluck of every live dir).
  module ProjectGroups
    module_function

    # folder_node_id => project, for every project that claims a folder. ONE query.
    def claims(user) = user.maker_projects.where.not(folder_node_id: nil).index_by(&:folder_node_id)

    # How the PROJECTS are ordered (2026-12-08: the page's one Sort control orders the projects as well
    # as the things inside them). `:name` is A to Z. `:listed` is the order the items were handed in:
    # each project sits where its FIRST item does, so when the page sorts newest-first, the project
    # holding the newest item leads. That costs nothing, because the page has already sorted.
    ORDERS = %i[name listed].freeze

    # [[project, items], ...] in display order: the projects in `order`, then the items in no project
    # (project nil) LAST under either order, so the loose things never split the projects. Each group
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
end
