# The bundle: every file the visitor's browser fetches and zips, and the path each has inside the
# zip, which the public BOM CSV names too. Read off `#shown_rows`, so the zip never carries what
# the page does not show.
module Project::Publication::Bundle
  extend ActiveSupport::Concern

  # One file the browser will fetch and zip. `path` is folder-relative, the path inside the zip;
  # the owner's library filing is not the visitor's vocabulary. `url` is the public file route: the
  # bundle is assembled in the browser from the page's own downloads, so no extra byte passes
  # through Rails (§15).
  BundleFile = Data.define(:path, :size, :url)

  # Every file the bundle button will fetch: `#shown_rows`, which already leaves out backups and
  # anything under a hidden folder.
  #
  # No `permits?` per row, on purpose: every listing row is a live, visible file beneath the
  # project folder, which is exactly `permits?`'s ancestry arm, and a second authority over the
  # same fact is what this class exists to prevent. Dot-files, `.git` internals and build output
  # never enter the listing.
  #
  # The list is capped at FILE_CAP, and the manifest says so with `truncated`, so a partial bundle
  # never passes as complete.
  #
  # No `panel_visible?("attachments")` gate: `attachments` is in Project::PanelLayout::ALWAYS, so the
  # gate could never be false. If it ever leaves ALWAYS, add the gate here and to the manifest's
  # `truncated`; public_bundle_test.rb asserts the membership so this goes red.
  #
  # A hidden subfolder's files are left out (already dropped by `#shown_rows`), but each still
  # answers its direct link: permission is by folder claim, never by panel, so `#deliverable!` is
  # untouched. Only what this page advertises changes. Bom::Csv agrees by construction, through
  # `#bundle_path_for`.
  def bundle_files
    @bundle_files ||= shown_rows.map { |row| BundleFile.new(path: bundle_path(row), size: row.node.size.to_i,
                                                            url: file_url_for(row.node_id, download: true)) }
                                .sort_by(&:path)
  end

  # The path this node has inside the bundle, or nil when the bundle does not carry it (outside the
  # folder, past a cap, under a hidden folder, or a backup). `Bom::Csv` writes the bare name on
  # nil. It must read `#shown_rows`, the list `#bundle_files` is built from, or it names zip paths
  # the bundle never carries.
  def bundle_path_for(node_id)
    row = shown_row(node_id)
    row && bundle_path(row)
  end

  # The public BOM as CSV, asked of this object so its `file` column and permission check are the
  # page's.
  def bom_csv = Bom::Csv.render(bom_lines, self)

  private

  # `#shown_rows`' own row for one node_id, or nil. Built once, never per lookup, the same shape
  # as `Project::FolderListing#row_for`.
  def shown_row(node_id) = (@shown_rows_by_id ||= shown_rows.index_by(&:node_id))[node_id]

  # Folder-relative, from the row's own `section`, never re-derived. "" is the folder's root, so a
  # README lands at the top of the zip.
  def bundle_path(row)
    section = row.section.to_s
    section.empty? ? row.node.name : "#{section}/#{row.node.name}"
  end
end
