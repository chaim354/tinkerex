# THE USER-LEVEL HALF OF HOW PROJECT FOLDERS FILE THEMSELVES: the sweeps that run over every project
# a user has, and the questions asked before a project is known. Each method hands its arguments to
# the nested Project object that does the work and answers exactly what it answers. The project-level
# half is Project::Filing; the rules are docs/invariants/project-intake.md's.
module User::ProjectFiling
  extend ActiveSupport::Concern

  # Adopt every unclaimed folder under `Projects/` — Project::Discovery.for_user.
  def discover_projects(cap: nil) = Project::Discovery.for_user(user: self, cap:)

  # Sweep every project that has a folder, under one shared cap — Project::Intake.for_user.
  def intake_projects(dry_run: false, cap: nil) = Project::Intake.for_user(user: self, dry_run:, cap:)

  # Sweep the project whose folder holds `node`, or answer nil — Project::Intake.for_node.
  def intake_project_owning(node) = Project::Intake.for_node(user: self, node:)

  # Where a file saved at `parent_node_id` will be filed, and what already sits there —
  # Project::Intake.destination_for.
  def filing_destination_for(parent_node_id:, name:) =
    Project::Intake.destination_for(user: self, parent_node_id:, name:)

  # { node_id => model_id } for the model that owns each node — Project::Attacher.owners_by_node.
  def model_owners_by_node(node_ids) = Project::Attacher.owners_by_node(self, node_ids)

  # folder_node_id => project for every project that claims a folder — Project::Groups.claims.
  def projects_by_folder = Project::Groups.claims(self)
end
