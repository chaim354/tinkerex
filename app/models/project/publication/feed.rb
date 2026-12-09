# The feed: the build log and the releases as one capped Atom stream, built from
# Project::Publication's own layout so a hidden panel's items stay out of it.
module Project::Publication::Feed
  extend ActiveSupport::Concern

  # A cap, not a page size: there is no "older entries" link. A reader polls the newest N, and
  # every poll must not render every rich-text body the project has.
  FEED_CAP = 50

  # One thing that happened, of either kind. A `Data` rather than the records because the two are
  # merged and sorted, and their time columns differ. `html` is already-rendered, sanitized markup
  # (Action Text's own), never raw user text.
  FeedItem = Data.define(:kind, :id, :title, :time, :html, :url)

  # The build log and the releases as one list, newest first, capped.
  #
  # `page_url` is passed in because an Atom feed needs absolute URLs and this app configures no
  # `default_url_options` for routes, so building one here raises outside a request; the
  # controller knows the host the visitor actually reached.
  #
  # The two kinds are merged and sorted once, as one stream. The sort key carries the id after the
  # time so items in the same second have a stable order.
  #
  # Its own bounded readers, not the page's unbounded memos: each side takes the newest FEED_CAP,
  # so the merge never needs more.
  #
  # A hidden panel's items are absent from the feed, not just off the page: a feed keeps a copy.
  # Each kind is gated separately, because the two panels are hidden separately.
  def feed_items(page_url:)
    newest_entries = panel_visible?("build_log") ? feed_entries : []
    newest_releases = panel_visible?("releases") ? feed_releases : []
    items = newest_entries.map do |entry|
      FeedItem.new(kind: :entry, id: entry.id, time: entry.logged_at, html: entry.body.to_s,
                   title: "Build log — #{entry.logged_at.strftime("%Y-%m-%d")}",
                   url: "#{page_url}#entry-#{entry.id}")
    end
    items += newest_releases.map do |release|
      count = release.files.size
      FeedItem.new(kind: :release, id: release.id, time: release.published_at,
                   title: "Release #{release.version}",
                   html: "#{release.notes}<p>#{count} #{count == 1 ? "file" : "files"} in this release.</p>",
                   url: "#{page_url}#release-#{release.id}")
    end
    items.sort_by { |item| [ item.time, item.id ] }.reverse.first(FEED_CAP)
  end

  private

  # The feed's two readers. Each is a lazy relation, so a hidden panel costs no query.
  def feed_entries
    project.build_log_entries.includes(:rich_text_body)
           .reorder(logged_at: :desc, id: :desc).limit(FEED_CAP)
  end

  def feed_releases = project.releases.includes(:files, :rich_text_notes).limit(FEED_CAP)
end
