# A model's "In projects" row: what it is already in, and what it could be attached to.
#
#   located   — the project whose folder holds the model (Model::Projects), or nil. A chip with
#               no ×: it is the project's by where it is.
#   linked    — non-archived projects holding an attachment row for a live file this model owns,
#               minus the located one. A chip with ×.
#   available — every other non-archived project, for the dropdown. None for a hollow model (its
#               attach would be refused) or a dismissed one (Models::ProjectsController#create
#               refuses it rather than put it back on a project through a side door).
#
# One rule for "linked", shared with Project::Models: a project's row on a file belongs to that
# file's owner model (Project::Attacher.owners_by_node, the oldest model row per file), and only
# while the file is live. Otherwise two models sharing a file would both show the project, and
# the newer one's × would detach the model the panel actually shows. A chip here is a card on
# that project's panel, and its × deletes exactly those owned rows.
#
# Archived projects are left out of `linked` and `available` as files/_attach leaves them out;
# `located` keeps one, because an archived project still claims its folder.
# Sorted by FileDetails#name_key's rule. Constant in query count.
class Model::ProjectChoices
  Choices = Data.define(:located, :linked, :available)

  def self.for(model)
    user = model.user
    located = Model::Projects.group(user, [ model ]).first&.project
    node_ids = model.file_attachments.map(&:node_id)
    owners = Project::Attacher.owners_by_node(user, node_ids)
    owned = node_ids.select { |id| owners[id] == model.id }
    linked_ids = if owned.empty?
      []
    else
      user.file_attachments
          .where(attachable_type: "Project",
                 node_id: user.nodes.present.where(node_id: owned).select(:node_id))
          .distinct.pluck(:attachable_id)
    end
    open = user.projects.where.not(status: "archived").to_a.reject { |p| p.id == located&.id }
    linked, available = open.partition { |p| linked_ids.include?(p.id) }
    available = [] if model.hollow? || model.dismissed_at.present?
    Choices.new(located:, linked: by_name(linked), available: by_name(available))
  end

  def self.by_name(projects) = projects.sort_by { |p| [ p.name.downcase, p.name ] }
  private_class_method :by_name
end
