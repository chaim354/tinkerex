# frozen_string_literal: true

# POST /mcp: the Model Context Protocol door (CLAUDE.md §14d).
#
# Stateless by design: each POST is one JSON-RPC message answered by a per-request server, with no
# session id, no SSE stream and no memory past the request, so it runs at any WEB_CONCURRENCY. That
# is why the SDK's own Rack transport (sessions in one process) is not used. GET is 405 naming POST;
# DELETE is 204 because there is no session to end.
#
# The credential is the device token, through V1::Authentication, exactly as /v1/* (§8). Nothing
# parses the body but the SDK: McpRequestGuard (config/initializers/mcp.rb) presets params to empty
# in front of the router, because Rails would otherwise parse and log every tool argument before
# authentication, and it enforces the size cap on Content-Length first. The bounded read below is
# the backstop for a chunked body with no length. A notification (nil answer) is 202 with no body.
#
# No rescue_from here, on purpose: what a tool can raise is mapped once in McpServer::Tool.call, and
# no bare ArgumentError is rescued (architecture_invariants_test.rb).
class McpController < ActionController::API
  include V1::Authentication

  # ParamsWrapper would add an `mcp` key to every JSON request; there is nothing to wrap or log.
  wrap_parameters false

  MAX_BODY = McpRequestGuard::MAX_BODY

  def create
    body = request.body.read(MAX_BODY + 1).to_s
    return head(413) if body.bytesize > MAX_BODY

    answer = McpServer.build(user: current_user, device: current_device).handle_json(body)
    return head(:accepted) if answer.nil?

    render json: answer
  end

  def show
    response.set_header("Allow", "POST")
    render json: { error: "method_not_allowed",
                   hint: "POST one JSON-RPC message to this URL with a device token as Bearer auth. " \
                         "This server keeps no session and streams nothing." },
           status: :method_not_allowed
  end

  def destroy = head(:no_content)
end
