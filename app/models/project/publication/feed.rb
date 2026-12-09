# THE FEED (stage 3, S3-6): the build log and the releases as one capped Atom stream, built from
# Project::Publication's own layout so a hidden panel's items stay out of it. Moved out of
# app/models/project/publication.rb verbatim; the controller still passes the page URL in.
module Project::Publication::Feed
  extend ActiveSupport::Concern

  # THE FEED IS CAPPED AND THE CAP IS NOT A PAGE SIZE — there is no "older entries" link and
  # there will not be one: a reader polls the newest N, and a project with 4000 build-log lines
  # must not hand every poll 4000 rendered rich-text bodies. 50 is what a reader shows.
  FEED_CAP = 50

  # One thing that happened, whatever kind of thing it was (stage 3, S3-6). A `Data` rather than
  # the records themselves BECAUSE the two kinds are merged: a build-log entry has `logged_at`
  # and a release has `published_at`, and a sort that had to ask which it was holding is the
  # shape that gets one kind's ordering wrong. `html` is already-rendered, already-sanitized
  # markup (Action Text's own, §15's text-only rule applied on the way in), never raw user text.
  FeedItem = Data.define(:kind, :id, :title, :time, :html, :url)

  # THE FEED (stage 3, S3-6): the build log and the releases as ONE list, newest first, capped.
  #
  # `page_url` IS PASSED IN RATHER THAN BUILT HERE, and that is not squeamishness about a service
  # naming a route — `#file_url_for` right below names one happily. It is that an ATOM feed needs
  # ABSOLUTE urls and this app configures no `default_url_options` for the routes (only for the
  # mailer), so `url_helpers.public_project_url` raises "Missing host to link to!" outside a
  # request. The controller has the request and knows the host the visitor actually reached; this
  # object does not, and inventing one would put a wrong hostname in every reader's history.
  #
  # THE TWO KINDS ARE MERGED AND SORTED ONCE, never rendered as two sections: a reader shows one
  # stream, and "what happened to this project, newest first" is one question. The sort key
  # carries the id after the time so two things logged in the same second have a stable order
  # rather than a database-dependent one.
  # ITS OWN BOUNDED READERS, NOT THE PAGE'S. `entries` and `releases` are the page's unbounded
  # memos; a feed that mapped over them loaded every build-log entry and every release, Action
  # Text bodies included, and then kept fifty (S3-6's review). Each side takes the newest
  # FEED_CAP, so the merge can never need more than that from either, and the query count stays
  # what the budget test pins.
  #
  # A HIDDEN PANEL'S ITEMS ARE ABSENT FROM THE FEED, NOT MERELY OFF THE PAGE (hardening,
  # 2026-09-08; tinkerex#283). The feed is one click from the page that hides them — a maker who
  # hid the build log and still fed every entry to any reader who subscribed would have published
  # exactly what they said not to publish, and a feed is the surface that keeps a copy. Each kind
  # is gated separately because the two panels are hidden separately: hiding `releases` must not
  # take the build log with it. An empty relation rather than a branch around the map, so the
  # merge, the sort and the cap below stay one path with one shape.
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

  # THE FEED'S OWN TWO READERS, extracted only so `#feed_items` can put each behind its panel gate
  # on one line (hardening, 2026-09-08; tinkerex#283). Each is a RELATION and each stays lazy: the
  # gate above decides whether it is ever loaded, so a hidden panel costs no query rather than
  # loading fifty rows and discarding them.
  def feed_entries
    project.build_log_entries.includes(:rich_text_body)
           .reorder(logged_at: :desc, id: :desc).limit(FEED_CAP)
  end

  def feed_releases = project.releases.includes(:files, :rich_text_notes).limit(FEED_CAP)
end
