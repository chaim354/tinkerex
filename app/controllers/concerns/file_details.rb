# What a file's page and the Library's inspector both say about one file: the attach control's two
# halves and the file's path in the library. Both render these through the same partials.
module FileDetails
  extend ActiveSupport::Concern

  private

  # The one comparator behind both halves of the attach control. Case-insensitive, with the raw name
  # as the tie-break so "beta"/"Beta" order deterministically.
  def name_key(project) = [ project.name.downcase, project.name ]

  # `[attached, projects]`: the projects the file is already in, and the rest for the dropdown
  # (re-attaching to one it is in would be a no-op). Two queries however many projects or
  # attachments there are; page_query_budget_test.rb pins that.
  def attach_choices_for(node)
    attachments = current_user.file_attachments
                              .where(node_id: node.node_id, attachable_type: "Project")
                              .includes(:attachable).to_a
    attached = attachments.filter_map { |a|
      [ a.attachable, a ] if a.attachable && a.attachable.status != "archived"
    }.sort_by { |project, _| name_key(project) }
    scope = current_user.projects.where.not(status: "archived")
    attached_ids = attachments.map(&:attachable_id)
    scope = scope.where.not(id: attached_ids) if attached_ids.any?
    # Both lists sort in Ruby with one comparator, never an SQL `order(:name)` on the dropdown: the
    # chips must sort in Ruby, and Postgres under a non-C locale collates differently from SQLite, so
    # the two lists would disagree in production only. No test leg can catch that.
    [ attached, scope.to_a.sort_by { |p| name_key(p) } ]
  end

  # Where this file is, root-relative. Library::Tree is one pluck of the user's dirs and an
  # in-memory walk, not a query per ancestor, and no port read.
  #
  # nil when the chain is broken, and the view then renders nothing: falling back to the bare name
  # would claim the file sits at the root. No scheme (smb://, file://), because the app cannot know
  # where the share is mounted on the maker's machine.
  def library_path_for(node, tree = current_user.library_tree)
    folder_path = tree.path_for(node.parent_node_id)
    folder_path && [ folder_path.presence, node.name ].compact.join("/")
  end
end
