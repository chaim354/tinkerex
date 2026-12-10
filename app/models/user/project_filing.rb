# The user-level half of how project folders file themselves: the sweeps over every project a user
# has, and the questions asked before a project is known. Each method delegates to the Project
# object that does the work, except #available_project_slug, which is asked of the user's own
# projects and answered here. The project-level half is Project::Filing; the rules are
# docs/invariants/project-intake.md's.
module User::ProjectFiling
  extend ActiveSupport::Concern

  # Adopt every unclaimed folder under `Projects/` — Project::Discovery.for_user.
  def discover_projects(cap: nil) = Project::Discovery.for_user(user: self, cap:)

  # Sweep every project that has a folder, under one shared cap — Project::Intake.for_user.
  def intake_projects(dry_run: false, cap: nil) = Project::Intake.for_user(user: self, dry_run:, cap:)

  # Sweep the project whose folder holds `node`, or answer nil — Project::Intake.for_node. The sweep
  # acts as the node's own user, so a node of another user's is nil here: no project of this
  # user's holds it, and asking must never run someone else's sweep.
  def intake_project_owning(node) = (Project::Intake.for_node(node) if node.user_id == id)

  # Where a file saved at `parent_node_id` will be filed, and what already sits there —
  # Project::Intake.destination_for.
  def filing_destination_for(parent_node_id:, name:) =
    Project::Intake.destination_for(user: self, parent_node_id:, name:)

  # { node_id => model_id } for the model that owns each node — Project::Attacher.owners_by_node.
  def model_owners_by_node(node_ids) = Project::Attacher.owners_by_node(self, node_ids)

  # folder_node_id => project for every project that claims a folder — Project::Groups.claims.
  def projects_by_folder = Project::Groups.claims(self)

  # A project slug an unattended run cannot fail on: nobody is there to read a validation error.
  # Covers a collision (`Projects/desk-lamp` beside `Projects/Desk Lamp`) and a blank slug (a purely
  # non-Latin name slugifies to "").
  #
  # Project#ensure_slug is deliberately left alone: a human typing a duplicate name should be told.
  def available_project_slug(from:)
    base = Project.slugify(from)
    base = "project" if base.blank?
    candidate = base
    n = 2
    while projects.exists?(slug: candidate)
      candidate = "#{base}-#{n}"
      n += 1
    end
    candidate
  end
end
