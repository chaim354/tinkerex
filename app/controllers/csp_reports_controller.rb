# Collects violation reports for the report-only CSP. Without it, report-only measures nothing:
# violations would exist only in each visitor's console.
#
# Deliberately not ApplicationController: violations fire on anonymous pages (sign-in, sign-up,
# password reset), so this must work with no session, and a machine-to-machine report should touch
# as few app concerns as possible.
class CspReportsController < ActionController::Base
  # The browser POSTs this itself, with no CSRF token. There is nothing to forge: it authenticates
  # nobody and changes no state, it only logs.
  skip_forgery_protection

  # Unauthenticated and public, so a log-flood target: rate-limited per IP, far above a broken page's
  # burst and far below an unreadable log. Counts in config.action_controller.cache_store, which must
  # be a real store (NullStore#increment returns nil, so a throttle on it never fires).
  rate_limit to: 30, within: 1.minute,
             with: -> { head :too_many_requests }

  # A real report is a few KB. The raw body is read and capped, because no Rails parser is
  # registered for `application/csp-report`: `params` would be empty and silently log nothing.
  MAX_BODY_BYTES = 16_384

  # Always 204: the browser discards the response, and an error would only interest a scanner.
  def create
    body = request.raw_post.to_s
    return head(:no_content) if body.empty? || body.bytesize > MAX_BODY_BYTES

    report = JSON.parse(body)["csp-report"]
    return head(:no_content) unless report.is_a?(Hash)

    Rails.logger.warn("[csp-violation] #{summary(report).to_json}")
    head :no_content
  rescue JSON::ParserError
    head :no_content
  end

  private

  # A fixed, truncated subset, never the whole report: it is attacker-supplied JSON of any shape,
  # and its URLs can carry private query strings into the log. Keep which rule broke where.
  FIELDS = %w[document-uri violated-directive effective-directive blocked-uri
              source-file line-number status-code disposition].freeze

  # URL fields lose their query string before logging: an unlisted project's URL carries its
  # credential (`?k=<token>`), and a blocked-uri can be a signed URL (csp_report_test).
  URL_FIELDS = %w[document-uri blocked-uri source-file].freeze
  MAX_FIELD_CHARS = 300

  def summary(report)
    FIELDS.each_with_object({}) do |field, out|
      value = report[field]
      next if value.nil? || value == ""

      value = value.split("?", 2).first if URL_FIELDS.include?(field) && value.is_a?(String)
      out[field] = value.is_a?(String) ? value.truncate(MAX_FIELD_CHARS) : value
    end
  end
end
