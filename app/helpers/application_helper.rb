module ApplicationHelper
  # The page the user arrived from, when it is provably one of ours, and `default` otherwise. Used
  # for the top bar's Back href and for redirects that land where a button was pressed.
  #
  # The referer, not a `?return_to=` param: a page is reachable from many places, and a param would
  # be several call sites that must agree plus one that gets forgotten and silently falls back. Turbo
  # sets the referer on link navigations as a full load does.
  #
  # Never an open redirect: scheme, host and port are compared against this request's and then
  # discarded, so only a root-relative path ever reaches an `href`. A cross-origin referer is
  # dropped, not sanitised. (§14d)
  #
  # A referer equal to the current page falls back to `default`: adding a note or resolving a move
  # conflict redirects to the same page, and a Back pointing at itself reads as broken. Compared on
  # path+query, so `?x=1` and `?x=2` differ.
  def back_target_path(default:)
    referer = safe_referer_path
    return default if referer.nil?
    return default if referer == request.fullpath

    referer
  end

  # The private spelling of "the URL of a derived asset", and the only one. `url_for(preview.asset)`
  # is a signed blob URL that never expires and checks nobody, so it may be used only on a
  # session-authed page. A public page uses `Project::Publication#preview_url_for`, which checks the
  # project's permission and expires.
  #
  # Shared partials therefore build no URL themselves: each takes it as a strict local, and the
  # Public seam guard refuses `url_for` in them (docs/invariants/files-preview.md).
  #
  # nil for every row with no picture, so callers can pass it unconditionally. `showable?`, not
  # `current_build?`: an older build's picture stays up while its rebuild runs.
  def preview_src(preview)
    return nil unless preview&.showable?

    url_for(preview.asset)
  end

  # Every timestamp on a page, in one zone and one of three spellings:
  #
  #   :absolute  2026-11-01 22:09     the default: a row, a panel, an entry
  #   :date      2026-11-01           where the day is the fact (added, updated, printed, released)
  #   :relative  10 minutes ago       where recency is the fact (a repo's head, a device's last use)
  #
  # Always a `<time>`: `datetime` is ISO 8601 in the app's zone and `title` the full local time with
  # its zone, so a relative or date-only label still answers "exactly when?" on hover. The zone
  # (config.time_zone, lib/tinkerex/time_zone.rb) is applied here to whatever arrives, so a note and
  # its file saved in the same minute read the same minute. A Date prints its day and has no title.
  # nil renders as "" so a call site keeps its own placeholder.
  #
  # These are the whole vocabulary: no `strftime`, `to_fs(` or `time_ago_in_words` in app/views
  # (test/integration/web/time_format_test.rb).
  TIME_FORMATS = { absolute: "%Y-%m-%d %H:%M", date: "%Y-%m-%d" }.freeze
  TIME_TITLE = "%Y-%m-%d %H:%M:%S %Z".freeze
  TIME_STYLES = %i[absolute date relative].freeze

  def time_at(time, style: :absolute, **attrs)
    # The style is checked before the nil shortcut, so a typo at a nullable call site fails on the
    # first render.
    raise ArgumentError, "time style #{style.inspect} is not one of #{TIME_STYLES.join(', ')}" unless TIME_STYLES.include?(style)
    return "" if time.nil?

    if plain_date?(time)
      return content_tag(:time, time_label(time, style:), datetime: time.iso8601, **attrs)
    end

    at = time.in_time_zone
    content_tag(:time, time_label(at, style:), datetime: at.iso8601, title: at.strftime(TIME_TITLE), **attrs)
  end

  # The label alone, as plain text, for a caller that is not a view (the history panel's JSON).
  def time_label(time, style: :absolute)
    raise ArgumentError, "time style #{style.inspect} is not one of #{TIME_STYLES.join(', ')}" unless TIME_STYLES.include?(style)
    return "" if time.nil?
    return relative_label(time.in_time_zone) if style == :relative
    return time.strftime(TIME_FORMATS[:date]) if plain_date?(time)

    time.in_time_zone.strftime(TIME_FORMATS.fetch(style))
  end

  # A FileInfo / Node mtime is unix nanoseconds; reading it as seconds overflows. #time_at puts the
  # instant in the app's zone.
  def time_from_nanos(nanos)
    nanos && Time.at(nanos / 1_000_000_000)
  end

  private

  # The referer as a root-relative path, or nil. The header is client-supplied, so a malformed one
  # degrades to "no referer" rather than a 500.
  def safe_referer_path
    raw = request.referer.presence
    return nil if raw.nil?

    uri = URI.parse(raw)
    return nil unless uri.host == request.host && uri.port == request.port
    return nil unless uri.scheme == request.scheme
    return nil if uri.path.blank?
    # "//x" is a protocol-relative URL to a browser: `redirect_to` would raise OpenRedirectError and
    # an href would leave the site.
    return nil if uri.path.start_with?("//")

    uri.query.present? ? "#{uri.path}?#{uri.query}" : uri.path
  rescue URI::InvalidURIError
    nil
  end

  def plain_date?(time) = time.is_a?(Date) && !time.is_a?(DateTime)

  # "in 3 minutes" for a time ahead of the clock (an author's fast clock can do that), "3 minutes
  # ago" otherwise.
  def relative_label(at)
    words = distance_of_time_in_words(at, Time.current)
    at.future? ? "in #{words}" : "#{words} ago"
  end

  # One spelling for a toolbar count: the number delimited, and the noun pluralised against the raw
  # count (`pluralize` on "1,000" would agree with a String). Text only; where the count sits is the
  # toolbar's business. Built directly rather than by editing `pluralize`'s output, which would
  # corrupt a label whose own text contains the digits ("3 3d models").
  def count_label(count, singular, plural = nil)
    word = count == 1 ? singular : (plural || singular.pluralize)
    "#{number_with_delimiter(count)} #{word}"
  end
end
