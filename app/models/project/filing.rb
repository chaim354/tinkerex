# How a project's folder files itself, spoken on the project. Each method delegates to the nested
# object that does the work and answers exactly what that object answers, so callers outside
# app/models name the project, never the object. Nothing here decides anything; the rules are the
# objects' own and docs/invariants/project-intake.md's.
#
# Every method acts as the project's owner. The nested objects are built from the project and read
# the user off it, so no method here takes one: a user passed beside a project could only disagree
# with it. What a caller may still hand in is a second record, a node or a model, and the object
# that acts on it refuses one of another user's (Project::Attacher#same_owner!).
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

  # Save a project built from a form and make its `Projects/<slug>` folder — Project::Creation.save.
  def save_with_folder = Project::Creation.save(self)

  # Attach `node`, moving it into this project's folder where the policy allows —
  # Project::Attacher#call.
  def attach(node) = attacher.call(node)

  # Attach a model's live files as a bundle — Project::Attacher#attach_model.
  def attach_model(model) = attacher.attach_model(model)

  # Finish a move the attach could not do — Project::Attacher#relocate.
  def relocate(node, new_name: nil) = attacher.relocate(node, new_name:)

  # Why moving `node` into this project's folder would be refused, or nil —
  # Project::Attacher#refusal_for.
  def relocation_refusal_for(node) = attacher.refusal_for(node)

  # The model whose bundle `node` belongs to, or nil — Project::Attacher#model_owning.
  def model_owning(node) = attacher.model_owning(node)

  # The attach picker's rows for `nodes` — Project::AttachPicker.rows.
  def attach_picker_rows(nodes) = Project::AttachPicker.rows(project: self, nodes:)

  # Sweep this project's folder: attach what is in it and file what is loose at its root —
  # Project::Intake.for_project.
  def intake(dry_run: false, move: true) = Project::Intake.for_project(self, dry_run:, move:)

  # What this project's folder holds — Project::FolderListing. `tree:` and `file_cap:` are its own.
  def folder_listing(**options) = Project::FolderListing.new(user, self, **options)

  private

  def attacher = Project::Attacher.new(self)
end
