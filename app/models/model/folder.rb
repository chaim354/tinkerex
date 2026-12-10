# The one answer to "which 3D model does this folder show?", read by the Library's model strip.
#
# Keyed on `folder_node_id`, not `auto_node_id`: an imported model sets only the first, an auto
# folder model sets both to the folder, and a one-file auto model's `auto_node_id` is a file on a
# shelf (docs/invariants/model-intake.md).
#
# Never calls `ensure_library_folder!`: rendering a folder must not mint one.
module Model::Folder
  module_function

  # The catalogued model whose strip the Library shows in this folder, or nil. An emptied auto model
  # is hidden as the 3D models view hides it (hidden, not dismissed). Several rows can name one
  # folder (a stale auto row beside an import), so the oldest visible one wins. Does not check a
  # project's claim: the Library already holds that answer (Library::Listing::InFolder#folder_project).
  def model_in(user, folder_node_id)
    user.models.catalogued.includes(:file_attachments)
        .where(folder_node_id:).order(:id)
        .detect { |model| !model.hollow? }
  end
end
