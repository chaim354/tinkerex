# The Library's type filter, read one way: every door that reads `?ext=` goes through the same
# whitelist. `FilesController::EXT_RE` and `::MAX_EXTS` resolve through the include, and other files
# read them there.
module FileTypeFilter
  extend ActiveSupport::Concern

  # A file extension is 1-8 lowercase alphanumerics. Anything else is dropped, not escaped or
  # rejected: it arrives in a hand-editable URL, and the plain folder view is the honest fallback.
  # The whitelist also bounds Library::Listing::Flat's LIKE, which sanitize_sql_like alone would not:
  # a huge `ext` would build hundreds of OR clauses.
  EXT_RE = /\A[a-z0-9]{1,8}\z/
  MAX_EXTS = 8

  private

  # `add_ext` is the type dropdown's param; it joins the list, so there is one code path. `.to_s` on
  # each, because `?ext[]=a` and `?ext[x]=y` arrive as an Array and a Parameters, which stringify into
  # something the whitelist drops.
  def resolve_exts
    [ params[:ext], params[:add_ext] ].compact_blank.map(&:to_s).join(",")
      .downcase.split(",").map(&:strip).select { |e| e.match?(EXT_RE) }.uniq.first(MAX_EXTS)
  end
end
