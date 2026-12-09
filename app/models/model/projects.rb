# Which project each model on the 3D models view sits in, so the view can group them.
#
# A model's project is the nearest folder at-or-above it that a project claims (`folder_node_id`).
# Where a model sits is Model.placements' answer: its own folder, or the folder that holds its
# file when its key is a file (which is why the walk never starts from the key itself). Archived
# projects still claim their folder (docs/invariants/model-intake.md), so their models stay
# grouped under them.
#
# Constant in query count, whatever the number of models or the depth of the tree; a caller that
# already holds the tree or the places hands them in. page_query_budget_test.rb pins this.
class Model::Projects
  Group = Data.define(:project, :models)

  # Groups in display order: projects, then the models in no project (project nil) last. Each
  # group keeps the models in the order handed in, so the page's sort holds inside every group.
  #
  # The walk and the order are Project::Groups', shared with the Laser, CNC and Design places, so a
  # file and a model in the same folder always group under the same project. `order:` orders the
  # projects (Project::Groups::ORDERS).
  def self.group(user, models, tree: nil, places: nil, order: :name)
    return [] if models.empty?

    projects = Project::Groups.claims(user)
    return [ Group.new(project: nil, models:) ] if projects.empty?

    tree ||= Library::Tree.new(user)
    places ||= Model.placements(user, models, tree:)
    Project::Groups.by_folder(models, projects:, tree:, order:) { |model| places[model.id] }
                        .map { |project, members| Group.new(project:, models: members) }
  end
end
