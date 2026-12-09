# THE LIBRARY'S TYPE FILTER, READ ONE WAY: FilesController#index lists by it and
# Files::ScansController#create carries it back onto the page a rescan lands on, so both read
# `?ext=` through the same whitelist. `FilesController::EXT_RE` and `FilesController::MAX_EXTS`
# still resolve (FilesController includes this), and the files that cite them read them there.
module FileTypeFilter
  extend ActiveSupport::Concern

  # A file extension is 1-8 lowercase alphanumerics. ANYTHING ELSE IS DROPPED, not escaped and not
  # rejected with an error: this arrives in a URL a user can hand-edit or a crawler can mangle, and
  # falling back to the ordinary folder view is the honest answer to "that isn't an extension".
  # The whitelist is also what bounds FilesController#index's LIKE -- sanitize_sql_like alone would still let a
  # 4KB `ext` build a query with hundreds of OR clauses, and it would still let LIKE's own
  # wildcards (`%`, `_`) through as characters the escape then has to neutralise one by one.
  EXT_RE = /\A[a-z0-9]{1,8}\z/
  MAX_EXTS = 8

  private

  # `add_ext` is the type dropdown's own param; it simply joins the list, so there is one filter
  # param and one code path rather than two ways to say the same thing. (It was the free-text field
  # beside the chips before the dropdown replaced both.) `.to_s` on each, because `?ext[]=a` and
  # `?ext[x]=y` hand us an Array and a Parameters -- both stringify into something the whitelist
  # below then drops, which is the point.
  def resolve_exts
    [ params[:ext], params[:add_ext] ].compact_blank.map(&:to_s).join(",")
      .downcase.split(",").map(&:strip).select { |e| e.match?(EXT_RE) }.uniq.first(MAX_EXTS)
  end
end
