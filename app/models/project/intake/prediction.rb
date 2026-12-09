# WHAT A SAVE INTO A PROJECT FOLDER'S ROOT WILL COLLIDE WITH ONCE THE SWEEP FILES IT — the
# sweep-side half of the two collision checks (docs/invariants/project-intake.md). Moved out of
# app/models/project/intake.rb verbatim; asked by a save door BEFORE it writes, never by the sweep.
module Project::Intake::Prediction
  extend ActiveSupport::Concern

  # Where a file named `name`, landing at `parent_node_id`, will END UP once this sweep files it
  # — and what is already sitting there. `folder` is the category folder's NAME (it may not exist
  # yet); `occupied_by` is the live file already holding that name inside it, or nil.
  Destination = Data.define(:project, :folder, :occupied_by)

  class_methods do
    # ASK BEFORE WRITING. A door's own collision check looks at the folder the USER PICKED; this
    # sweep's looks at the CATEGORY folder it files into. Those are different folders, and a re-save
    # slips straight between them: the first copy has already moved to `design/`, leaving the picked
    # folder vacant, so the door accepts a name the sweep then cannot place — and the second copy
    # sits at the project root through every later sweep, forever. Reproduced end to end
    # (harbor-number-v4.svg, saved twice). That is CLAUDE.md §12 item 11, recorded as an open
    # product question; this is the half of it that actually bites.
    #
    # nil FOR ANYTHING THAT IS NOT A PROJECT FOLDER'S OWN ROOT — the same question §14f's sort rule
    # asks ("ROOT = INBOX") and the same one ProjectIntakeJob.nudge asks, so a save into an ordinary
    # library folder has no category destination and keeps today's behaviour untouched.
    #
    # IT CREATES NOTHING. The category folder is looked up, never ensured: a read that mkdirs as a
    # side effect of being asked is the bug Projects::AttachmentRelocationsController#create shipped, and
    # the reason #live_folder reads `folder_node_id` rather than calling
    # Project#ensure_library_folder!. A folder that does not exist yet simply cannot be occupied.
    #
    # THE FOLDER NAME COMES FROM Project::Folders.folder_for(user, name) — reading the SAME
    # per-user filing rules #place's own memoized lookup reads a moment later (Project::Intake#folder_for),
    # so what this predicts and what the sweep does cannot disagree as long as the user's rules
    # have not changed in between. Not a second copy of the vocabulary (§14d: add an extension in
    # ROLE_BY_EXT only; stage 3 S3-1: edit a folder on the Shelves page, not here).
    #
    # IT CANNOT ANSWER THE BOARD-ZIP QUESTION, AND THAT IS A PROPERTY OF WHEN IT RUNS. #place asks
    # `GerberArchive.for` about a node that EXISTS; this method is asked about a file a save
    # is ABOUT to write, so there are no bytes in the library to read and no node to read them
    # from. The one caller (Tools::AddonsController#resolve_placements) writes addon output — SVG
    # and 3MF — so no bundle in this repo or in chaim354/tinkerex-addons can reach the divergence.
    # WHAT KEEPS THE USER-FACING SENTENCE TRUE ANYWAY is the conflict's own Filing: the flash
    # reports the folder #place ACTUALLY tried, recorded on the row as it tried it, never
    # re-derived from a name here.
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
