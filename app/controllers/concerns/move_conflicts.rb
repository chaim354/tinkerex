# Resolve `?move_conflict=<attachment id>` into everything projects/_move_conflict.html.erb needs.
#
# Projects::AttachmentsController mints the param when an attach succeeded but the move into the
# project folder hit a name collision; it rides back to the file page or the project page, hence a
# concern.
#
# A controller concern, not view logic, so rendering never runs queries. `project.folder_node_id`
# is read, never `ensure_library_folder!` called: a GET of a bookmarked URL must not recreate a
# folder the user deleted.
#
# Scoped to current_user. nil is the answer for every case where no prompt can be built (missing,
# stale or foreign id, tombstoned file, no folder, already resolved): a 404 for a transient prompt
# would be worse than silence.
module MoveConflicts
  extend ActiveSupport::Concern

  # What the partial renders and nothing else. The attachment is not carried on purpose: the
  # relocation takes a node_id, and an unread member would suggest the prompt still owns the row.
  ConflictPrompt = Data.define(:project, :node, :suggested_name)

  private

  def move_conflict_prompt
    id = params[:move_conflict].presence
    return nil unless id && current_user

    # `attachable_type` is a guard: the table also holds attachments to Models and build-log
    # entries, and the partial treats `project` as a Project throughout. Without it a model
    # attachment's id 500s the page, or worse, renders a prompt for an unrelated move.
    #
    # It also makes reading `attachment.attachable` unscoped safe, because every writer of this table
    # resolves its parent from current_user. Keep that true for any new writer, including bulk ones:
    # Project::Attacher#attach_bundle's insert_all sets user_id and the attachable columns by hand.
    attachment = current_user.file_attachments
                             .find_by(id: id, attachable_type: "Project")
    return nil unless attachment

    project = attachment.attachable
    node = current_user.nodes.present.find_by(node_id: attachment.node_id)
    return nil unless project && node && project.folder_node_id.present?

    # Re-check the prompt's own premise, "a file with that name is already in the project's
    # folder": the param outlives the collision (Back, a retyped id). Asking "did the move happen?"
    # instead would prompt for an empty folder or a sibling deleted since. `except_node_id` stops a
    # file already in the folder colliding with itself.
    return nil unless Node.name_taken?(current_user, parent_node_id: project.folder_node_id,
                                       name: node.name, except_node_id: node.node_id)

    # Do not offer a button the service will refuse (a model's file, a file another project claims,
    # a directory). `user:` stays explicit: this project was reached through an attachment, so no
    # scope guarantees its owner.
    return nil if project.relocation_refusal_for(node, user: current_user)

    ConflictPrompt.new(
      project:, node:,
      # nil when "(2)" through "(9)" are all taken; the partial then explains without the button.
      suggested_name: Node.available_name(
        current_user, parent_node_id: project.folder_node_id, name: node.name
      )
    )
  end
end
