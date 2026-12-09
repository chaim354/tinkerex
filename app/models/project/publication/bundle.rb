# THE BUNDLE (stage 3, S3-6): every file the visitor's browser fetches and zips, and the path each
# one has inside that zip, which the public BOM CSV names too. Read off `#shown_rows`
# (Project::Publication::HiddenFolders), so the zip never carries what the page does not show.
# Moved out of app/models/project/publication.rb verbatim.
module Project::Publication::Bundle
  extend ActiveSupport::Concern

  # One file the browser will fetch and zip (stage 3, S3-6). `path` is FOLDER-RELATIVE, because
  # that is the path inside the zip — the owner's library filing ("Projects/desk-lamp/models") is
  # not the visitor's vocabulary, the same argument `#sections` makes for its headings. `url` is
  # the public file route, which is the whole point: the bundle is assembled in the visitor's
  # browser out of the same downloads the page already links, so no byte passes through Rails
  # that a plain download would not already have moved (§15).
  BundleFile = Data.define(:path, :size, :url)

  # EVERY FILE THE BUNDLE BUTTON WILL FETCH (stage 3, S3-6) — `#shown_rows`, the listing's own
  # rows minus the backups the page already leaves out (a rescue copy is noise to everyone but
  # the maker, and a visitor did not ask for two copies of a LightBurn file).
  #
  # NO `permits?` PER ROW, AND THAT IS AN ARGUMENT RATHER THAN AN OMISSION: every listing row is
  # a live, visible file beneath the project folder, which is exactly the ancestry arm of
  # `permits?`. Asking again would be a second authority over the same fact, the thing this class
  # exists to prevent. The dot-files and `.git` internals a visitor must never get are already
  # gone — `Project::FolderListing` filters on `Node.visible_entries` and never descends into a
  # dot-dir or a build-output dir (`Library::BuildOutput`, stage 4, S4-2, which is why a bundle
  # no longer carries a `node_modules/` tree) — which is the same reason the Files and folder
  # panels can render their rows without a check.
  #
  # THE LIST IS THE LISTING'S, SO IT IS CAPPED (FILE_CAP) and the manifest says so with
  # `truncated`. A bundle that silently held the first 300 files of a 900-file folder would be a
  # lie the visitor cannot detect; one that says "first 300" is a partial answer they can.
  #
  # NO `panel_visible?("attachments")` GATE HERE, AND ITS ABSENCE IS THE ARGUMENT (hardening,
  # 2026-09-08; tinkerex#283). The rule the feed and the BOM CSV follow — a hidden panel's
  # document is absent, not empty-but-present — has nothing to bite on for the bundle, because
  # `attachments` is in Project::Kind::ALWAYS: no preset and no override may hide the folder
  # panel (`layout_for` subtracts ALWAYS from `hidden`), so `panel_visible?("attachments")` is
  # true for every project that can exist and a gate on it could never be false. Writing one
  # anyway would be a guard no mutation can drive red (§15) that reads to the next person as
  # protection the layout does not actually offer. IF `attachments` EVER LEAVES `ALWAYS`, ADD THE
  # GATE HERE AND TO the manifest's `truncated` — public_bundle_test.rb asserts that membership
  # directly so this comment goes red rather than quietly becoming wrong.
  #
  # A HIDDEN FOLDER'S FILES ARE NOT IN IT (2026-09-08, folder panels; spec decision 2). That IS a
  # panel gate, and it does not contradict the paragraph above: `attachments` cannot be hidden, a
  # SUBFOLDER can, and a maker who took a folder off their public page did not mean to leave it in
  # the zip that page's own button builds. `#shown_rows` has already dropped them, at any depth
  # and past FILE_CAP alike, so there is nothing to reject here.
  #
  # THE FILE ITSELF STILL ANSWERS ITS DIRECT LINK, and that is the same decision: permission is by
  # folder claim (`#permits?`), never by panel, so `#deliverable!` is untouched and a URL a README
  # or a BOM row already handed out keeps working. What changes is only what this page ADVERTISES.
  # Bom::Csv agrees by construction. Its `file` column names `#bundle_path_for`, which reads
  # this same list, so a BOM line pointing at a hidden folder's file or at a backup names the bare
  # file. It never names a path the zip does not carry.
  def bundle_files
    @bundle_files ||= shown_rows.map { |row| BundleFile.new(path: bundle_path(row), size: row.node.size.to_i,
                                                            url: file_url_for(row.node_id, download: true)) }
                                .sort_by(&:path)
  end

  # The path this node has INSIDE the bundle, or nil when the bundle does not carry it: outside the
  # folder, past FILE_CAP, in a repository DIR_CAP never entered, under a hidden folder, or a
  # backup. `Bom::Csv` names it in the `file` column so a row of the CSV points at a file in
  # the same zip, and on nil it writes the bare name. Hidden is not unpermitted, and the name is
  # not a secret. It reads `#shown_rows`, the list `#bundle_files` is built from, because when it
  # read the listing it named zip paths for backups the bundle never carries.
  def bundle_path_for(node_id)
    row = shown_row(node_id)
    row && bundle_path(row)
  end

  # THE PUBLIC BILL OF MATERIALS AS CSV — Bom::Csv over this page's own BOM lines, asked of this
  # object so the CSV's `file` column and its permission check are the page's (see Bom::Csv).
  def bom_csv = Bom::Csv.render(bom_lines, self)

  private

  # `#shown_rows`' own row for one node_id, or nil. Built once, never per lookup, the same shape
  # as `Project::FolderListing#row_for`.
  def shown_row(node_id) = (@shown_rows_by_id ||= shown_rows.index_by(&:node_id))[node_id]

  # FOLDER-RELATIVE, from the row's OWN `section` — the display path the listing computed while
  # it built the tree, never re-derived by walking node_id chains a second time (that class's own
  # rule). "" is the folder's root, so a README lands at the top of the zip as `README.md`.
  def bundle_path(row)
    section = row.section.to_s
    section.empty? ? row.node.name : "#{section}/#{row.node.name}"
  end
end
