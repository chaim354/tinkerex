# Every photo a project page shows: the folder's image rows plus every live build-log entry photo,
# deduped, in name order. The one definition, shared by the private and public pages so they
# cannot drift about what counts as a photo.
#
# An entry photo usually lives outside the folder, so it is read from `page_nodes` (the page's
# live-node union), not the listing. In memory over inputs the page already loaded: no query, which
# page_query_budget_test.rb pins.
module Project::Photos
  def self.rows(listing:, entries:, page_nodes:)
    folder_rows = listing.all_rows.select { |r| r.role == "image" }
    entry_rows = entries.flat_map(&:file_attachments)
                        .filter_map { |a| page_nodes[a.node_id] }
                        .map { |node| Project::FolderListing::Row.new(node:, attachment: nil, linked: true, section: nil) }
    (folder_rows + entry_rows).uniq(&:node_id).sort_by { |r| r.node.name }
  end
end
