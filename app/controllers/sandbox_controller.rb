# GET /sandbox/:token/*path: an HTML file from the library, and the files beside it, served to run
# (docs/invariants/files-preview.md, "The sandbox door").
#
# A door of its own because user HTML at this app's origin is stored XSS. Here it is served under
# an enforcing `Content-Security-Policy: sandbox` that never grants `allow-same-origin`, so the
# document gets an opaque origin: it can run scripts and draw, but cannot read this app's cookies or
# pages. The header holds even when the URL is opened in its own tab.
#
# Enforcing, never report-only: browsers ignore `sandbox` in a report-only header, and the app's
# global policy is report-only. So the sandbox header is written by hand on every byte response, and
# `content_security_policy false` keeps the global policy (and its session-reading nonce) off the
# 404s and 304s too (sandbox_test.rb).
#
# No session: it stands on ActionController::Base like Public:: (§14d), the token is the credential
# (HtmlSandbox says why a cookie cannot be), and no response sets a cookie.
#
# The bytes come through the port's `read` on every backend, a deliberate exception to §15 bounded
# by the size check: an s3 redirect cannot carry these headers, and relative paths would resolve
# against the bucket instead of the library folder.
class SandboxController < ActionController::Base
  content_security_policy false

  # GET only, no session, so nothing to forge. Forgery protection would also refuse a `.js` file as
  # cross-origin JavaScript embedding, which is exactly what a sandboxed page loading its own script is.
  skip_forgery_protection

  # The public doors' budget: a public token is reachable by anyone who loaded the page.
  rate_limit to: Public::BaseController::ANONYMOUS_REQUESTS_PER_MINUTE, within: 1.minute,
             with: -> { head :too_many_requests }

  rescue_from FileLayer::NotFound do
    head :not_found
  end

  # An unmounted share or an unreachable store is retryable, never "gone" (§14a).
  rescue_from FileLayer::FetchError do
    head :service_unavailable
  end

  def show
    grant = HtmlSandbox.grant(params[:token])
    node = grant && HtmlSandbox.resolve(grant, params[:path])
    return head(:not_found) unless node

    info = FileLayer.current.stat(grant.owner, node_id: node.node_id)
    return head(:not_found) unless info&.content_token
    return head(:content_too_large) if info.size.to_i > HtmlSandbox::MAX_BYTES

    sandbox_headers!
    # The content token is the ETag. `private`, because the token in the URL is a credential and no
    # shared cache may keep the bytes; revalidated on every load so a save shows at once.
    return unless stale?(etag: info.content_token, public: false)

    bytes = FileLayer.current.read(grant.owner, node_id: node.node_id, content_token: info.content_token)
    send_data bytes, type: Marcel::MimeType.for(name: node.name), disposition: "inline"
  end

  private

  def sandbox_headers!
    response.headers["Content-Security-Policy"] = "sandbox #{HtmlSandbox::PERMISSIONS}"
    # The token is in the URL, so no request the page makes may carry it off-site in a Referer.
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers["X-Content-Type-Options"] = "nosniff"
  end
end
