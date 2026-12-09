# What a save into a project folder's root will collide with once the sweep files it: the
# sweep-side half of the two collision checks (docs/invariants/project-intake.md). Asked by a save
# door before it writes, never by the sweep.
module Project::Intake::Prediction
  extend ActiveSupport::Concern

  # Where a file named `name`, landing at `parent_node_id`, will end up once this sweep files it
  # — and what is already sitting there. `folder` is the category folder's name (it may not exist
  # yet); `occupied_by` is the live file already holding that name inside it, or nil.
  Destination = Data.define(:project, :folder, :occupied_by)

  class_methods do
    # Ask before writing. A door's own collision check looks at the folder the user picked; the
    # sweep files into a category folder. A re-save slips between them: the first copy has moved
    # to `design/`, so the door accepts the name, and the second copy then sits at the project root
    # forever because the sweep cannot place it (§12 item 11).
    #
    # nil for anything that is not a project folder's own root (the inbox), so a save into an
    # ordinary library folder is unaffected.
    #
    # It creates nothing: the category folder is looked up, never ensured, and a folder that does
    # not exist cannot be occupied.
    #
    # The folder name comes from Project::Folders.folder_for, the same per-user rules #place reads,
    # so the prediction and the sweep agree unless the rules change in between.
    #
    # It cannot answer the board-zip question: there are no bytes yet to open. The flash stays true
    # anyway because it reports the folder #place actually tried, recorded on the conflict's
    # Filing, never re-derived from a name here.
    def destination_for(user:, parent_node_id:, name:)
      return nil if parent_node_id.blank?

      project = user.projects.find_by(folder_node_id: parent_node_id)
      return nil unless project

      folder_name = Project::Folders.folder_for(user, name)
      folder = user.nodes.present.find_by(parent_node_id:, name: folder_name, kind: "dir")
      occupied = folder && user.nodes.present.find_by(parent_node_id: folder.node_id, name:,
                                                      kind: "file")
      Destination.new(project:, folder: folder_name, occupied_by: occupied)
    end
  end
end
