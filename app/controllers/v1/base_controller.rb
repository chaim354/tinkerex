module V1
  # The base of every v1/* controller, the device-token API (CLAUDE.md §14j). It stands on
  # ActionController::API and nothing from the sync server: a superclass must resolve when this file
  # loads, and the sync engine is not in this process.
  #
  # Deliberately no capability gate: no controller under app/controllers/v1/ calls
  # `require_capability!`.
  class BaseController < ActionController::API
    include ::V1::Authentication

    # No `rescue_from ArgumentError`, on purpose. A bare ArgumentError is a programming error (arity
    # drift, a renamed keyword) and must 500, not become a 422 that reports the interpreter's
    # message. A client-input error gets a named subclass and its own rescue_from, as
    # Node::Move::InvalidName does (base_controller_errors_test.rb).
    rescue_from ActiveRecord::RecordNotFound, with: :not_found
    rescue_from ActionController::ParameterMissing, with: :bad_request
    rescue_from ActiveRecord::RecordInvalid, with: :unprocessable
    rescue_from ActiveRecord::RecordNotUnique, with: :conflict

    private

    def not_found(_e) = render(json: { error: "not_found" }, status: :not_found)
    def bad_request(e) = render(json: { error: e.message }, status: :bad_request)
    def unprocessable(e) = render(json: { error: e.message }, status: :unprocessable_entity)
    def conflict(e) = render(json: { error: e.message }, status: :conflict)
  end
end
