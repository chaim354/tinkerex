# What a project's pages ask of it. Each method hands this project to the object that does the
# work, and returns that answer unchanged. An object built from the project reads the owner off
# it, the only user a project page acts as; one that is not is handed the owner beside it.
module Project::Page
  extend ActiveSupport::Concern

  class_methods do
    # The covers /u/:handle may draw, one per project, constant in the number of projects. The rule
    # is Project::Publication's (`.claimed?`), batched there.
    def permitted_cover_ids(owner, projects) = Project::Publication.permitted_cover_ids(owner, projects)
  end

  # Everything a public page may show, built fresh on every call: the object memoises the page's
  # reads, and a memo here would carry them past the request.
  def publication = Project::Publication.new(self)

  # Everything the maker's own page shows (Project::Hub), built fresh on every call for the same
  # reason. The options are what the request asked for: `editing:`, `at:`, `add:`, `draft:`.
  def hub(**options) = Project::Hub.new(self, **options)

  # Cuts a release from what the project holds right now (Release::Snapshot). Returns its Result;
  # raises Release::Snapshot::TagNotFound for a tag that is not there and RecordInvalid for a
  # version already taken.
  def release!(version:, notes: nil, git_tag: nil, repo_node_id: nil)
    Release::Snapshot.new(self).take(version:, notes:, git_tag:, repo_node_id:)
  end

  # The release composer's tag picker for this project's folder (Release::Tags).
  def release_tags(listing:, capabilities:) = Release::Tags.for(user:, listing:, capabilities:)

  # The panels this project's type hides that still hold rows (Project::HiddenRows).
  def hidden_rows(layout:, sheets: nil) = Project::HiddenRows.for(project: self, layout:, sheets:)

  # The Models panel: the models in this project's folder and those attached from elsewhere
  # (Project::Models).
  def models_panel(attached_node_ids:) = Project::Models.for(self, attached_node_ids:)

  # The type's label, "Laser project" and the like — never `kind.humanize` (Project::Kind).
  def kind_label = Project::Kind.label(kind)

  # The page editor's grammar (Project::LayoutDocument) over `layout`, with the description and the
  # cover read off this row.
  def layout_document(layout, folder_names, blocks: [], images: {}, files: {})
    Project::LayoutDocument.new(layout, folder_names, blocks:, images:, files:,
                                # The stored column, not the reader: `Project#cover_node_id` derives a
                                # cover when none is chosen, and drafting that would save the guess as an
                                # answer on every Save.
                                page: { "description" => description, "cover" => self[:cover_node_id] })
  end
end
