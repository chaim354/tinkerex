# WHAT A PROJECT'S PAGES ASK OF IT: its public face, its releases, the panels its type hides, its
# Models panel and its layout document. Each method hands this project (and its owner, who is the
# only user any project page acts as: every door loads it through `current_user.projects`) to the
# nested object that does the work, and returns that object's answer unchanged.
module Project::Page
  extend ActiveSupport::Concern

  class_methods do
    # The covers /u/:handle may draw, one per project, constant in the number of projects. The rule
    # is Project::Publication's (`.claimed?`), batched there.
    def permitted_cover_ids(owner, projects) = Project::Publication.permitted_cover_ids(owner, projects)
  end

  # EVERYTHING A PUBLIC PAGE MAY SHOW (Project::Publication), built fresh on every call: the
  # object memoises the page's reads, and a memo here would carry them past the request.
  def publication = Project::Publication.new(self)

  # CUTS A RELEASE FROM WHAT THE PROJECT HOLDS RIGHT NOW (Release::Snapshot). Returns its Result;
  # raises Release::Snapshot::TagNotFound for a tag that is not there and RecordInvalid for a
  # version already taken.
  def release!(version:, notes: nil, git_tag: nil, repo_node_id: nil)
    Release::Snapshot.call(user:, project: self, version:, notes:, git_tag:, repo_node_id:)
  end

  # The release composer's tag picker for this project's folder (Release::Tags).
  def release_tags(listing:, capabilities:) = Release::Tags.for(user:, listing:, capabilities:)

  # The panels this project's TYPE hides that still hold rows (Project::HiddenRows).
  def hidden_rows(layout:, sheets: nil) = Project::HiddenRows.for(project: self, layout:, sheets:)

  # The Models panel: the models in this project's folder and those attached from elsewhere
  # (Project::Models).
  def models_panel(attached_node_ids:) = Project::Models.for(user, self, attached_node_ids:)

  # The type's label, "Laser project" and the like — never `kind.humanize` (Project::Kind).
  def kind_label = Project::Kind.label(kind)

  # THE PAGE EDITOR'S ONE GRAMMAR (Project::LayoutDocument) over `layout`, with the description and
  # the cover read off this row.
  def layout_document(layout, folder_names, blocks: [], images: {}, files: {})
    Project::LayoutDocument.new(layout, folder_names, blocks:, images:, files:,
                                # THE STORED COLUMN, NOT THE READER: `Project#cover_node_id` derives a
                                # cover from the attachments when none is chosen, and drafting that value
                                # would write the guess back as an answer on every Save (found in review).
                                page: { "description" => description, "cover" => self[:cover_node_id] })
  end
end
