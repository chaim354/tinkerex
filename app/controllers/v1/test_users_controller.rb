module V1
  # Test-only signup: creates a confirmed password account so integration tests against a real
  # server can enroll devices via POST /v1/devices/login. Gated solely on ENABLE_TEST_SIGNUP (off by
  # default), not on RAILS_ENV, because test deployments run as production. The route is also drawn
  # in any non-production environment, and this controller's check is what keeps it closed there.
  # Never set it on a real production server: it bypasses email confirmation. A boot warning fires
  # while it is on.
  class TestUsersController < ActionController::API
    rescue_from ActionController::ParameterMissing do |e|
      render json: { error: e.message }, status: :bad_request
    end

    def create
      unless ENV["ENABLE_TEST_SIGNUP"].present?
        return render json: { error: "not_found" }, status: :not_found
      end

      email    = params.require(:email)
      password = params.require(:password)
      user = User.find_by(email:) ||
             User.create!(email:, password:, confirmed_at: Time.current)
      render json: { user_id: user.id, email: user.email }, status: :created
    rescue ActiveRecord::RecordInvalid => e
      render json: { error: e.message }, status: :unprocessable_entity
    end
  end
end
