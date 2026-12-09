# How a project's folder files itself, spoken on the project. Each method delegates to the nested
# object that does the work and answers exactly what it answers, so callers outside app/models name
# the project, never the object. Nothing here decides anything; the rules are the objects' own and
# docs/invariants/project-intake.md's.
#
# `user:` is the acting user and defaults to the project's owner. It stays a keyword because a
# caller that reached the project some other way (through an attachment) must name the user it
# means.
module Project::Filing
  extend ActiveSupport::Concern

  class_methods do
    # May a folder with this name become a project? Project::Discovery.adoptable_name? is the one
    # definition; the adoption door and the folder view's menu gate ask it here.
    def adoptable_name?(name) = Project::Discovery.adoptable_name?(name)

    # [[project, items], ...] in display order — Project::Groups.by_folder.
    def group_by_folder(items, projects:, tree:, order: :name, &) =
      Project::Groups.by_folder(items, projects:, tree:, order:, &)
  end

  # Save a project built from a form and make its `Projects/<slug>` folder — Project::Creation.
  def save_with_folder(user: self.user) = Project::Creation.call(user, self)

  # Attach `node`, moving it into this project's folder where the policy allows —
  # Project::Attacher#call.
  def attach(node, user: self.user) = attacher(user).call(node)

  # Attach a model's live files as a bundle — Project::Attacher#attach_model.
  def attach_model(model, user: self.user) = attacher(user).attach_model(model)

  # Finish a move the attach could not do — Project::Attacher#relocate.
  def relocate(node, user: self.user, new_name: nil) = attacher(user).relocate(node, new_name:)

  # Why moving `node` into this project's folder would be refused, or nil —
  # Project::Attacher#refusal_for.
  def relocation_refusal_for(node, user: self.user) = attacher(user).refusal_for(node)

  # The model whose bundle `node` belongs to, or nil — Project::Attacher#model_owning.
  def model_owning(node, user: self.user) = attacher(user).model_owning(node)

  # The attach picker's rows for `nodes` — Project::AttachPicker.rows.
  def attach_picker_rows(nodes, user: self.user) = Project::AttachPicker.rows(user:, project: self, nodes:)

  # Sweep this project's folder: attach what is in it and file what is loose at its root —
  # Project::Intake.for_project.
  def intake(user: self.user, dry_run: false, move: true) =
    Project::Intake.for_project(user:, project: self, dry_run:, move:)

  # What this project's folder holds — Project::FolderListing. `tree:` and `file_cap:` are its own.
  def folder_listing(user: self.user, **options) = Project::FolderListing.new(user, self, **options)

  private

  def attacher(user) = Project::Attacher.new(user:, project: self)
end
