# A project's 3D models, for its Models panel, derived on every render from existing rows; there is
# no project-model table, by decision.
#
#   In the folder: a catalogued model Model::Projects places in this project, asked of it rather
#     than re-derived so this panel and the 3D models view cannot disagree.
#   Linked: a catalogued model that owns one of the project's attached files, by
#     Project::Attacher's rule (the oldest model row per file).
#
# A model that is both shows once, as in the folder. A hollow model (Model#hollow?) never shows.
#
# `attached_node_ids` must be the project's live attachments only, so a model linked only through
# a deleted file gets no card. `owned_node_ids` is the attached files whose owner is shown here,
# which the page drops from "Linked from elsewhere" so each file appears once.
#
# Constant query count. It loads every catalogued model, as the 3D models view does.
class Project::Models
  Result = Data.define(:models, :linked_ids, :owned_node_ids)

  def self.for(project, attached_node_ids:)
    user = project.user
    owners = Project::Attacher.owners_by_node(user, attached_node_ids)
    catalogued = user.models.catalogued.includes(:file_attachments).to_a.reject(&:hollow?)
    return Result.new(models: [], linked_ids: Set.new, owned_node_ids: Set.new) if catalogued.empty?

    located = if project.folder_node_id
      Model::Projects.group(user, catalogued).find { |g| g.project&.id == project.id }&.models || []
    else
      []
    end
    located_ids = located.to_set(&:id)
    by_id = catalogued.index_by(&:id)
    linked = owners.values.uniq.filter_map { |id| by_id[id] }.reject { |m| located_ids.include?(m.id) }

    models = (located + linked).sort_by { |m| [ m.title.downcase, m.id ] }
    shown = models.to_set(&:id)
    Result.new(models:, linked_ids: linked.to_set(&:id),
               owned_node_ids: owners.select { |_, model_id| shown.include?(model_id) }.keys.to_set)
  end
end
