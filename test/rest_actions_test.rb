require "test_helper"

# Controllers expose the seven REST actions and nothing else. A new verb is a new resource with a
# controller of its own, never an eighth action on an existing one.
class RestActionsTest < ActiveSupport::TestCase
  REST = %w[index show new create edit update destroy].freeze

  # Public methods Devise defines the name of. They are framework hooks, not actions of ours.
  FRAMEWORK_HOOKS = {
    "ApplicationController" => %w[after_sign_in_path_for],
    "Users::OmniauthCallbacksController" => %w[openid_connect],
    "Users::RegistrationsController" => %w[after_inactive_sign_up_path_for]
  }.freeze

  # Routes Devise draws onto our subclasses of its controllers.
  DEVISE_ROUTES = %w[
    users/omniauth_callbacks#passthru users/omniauth_callbacks#openid_connect users/registrations#cancel
  ].freeze

  CONTROLLER_ROOT = Rails.root.join("app/controllers")

  test "no controller has a public method beyond the seven REST actions" do
    controllers = our_controllers
    assert_operator controllers.size, :>, 100, "the scan found too few controllers to mean anything"

    offenders = controllers.flat_map do |klass|
      extra = klass.action_methods.to_a - klass.superclass.action_methods.to_a - REST -
              FRAMEWORK_HOOKS.fetch(klass.name, [])
      extra.sort.map { |action| "#{klass.name}##{action}" }
    end

    assert_empty offenders, <<~MSG
      These public controller methods are not REST actions. Give the verb a resource controller of
      its own, or make a helper private:
        #{offenders.join("\n  ")}
    MSG
  end

  test "every route to one of our controllers names a REST action" do
    ours = our_controllers.map(&:controller_path).to_set
    routed = Rails.application.routes.routes.filter_map do |route|
      controller, action = route.defaults.values_at(:controller, :action)
      "#{controller}##{action}" if controller && action && ours.include?(controller)
    end.uniq
    assert_operator routed.size, :>, 150, "the scan found too few routes to mean anything"

    offenders = routed.reject { |target| REST.include?(target.split("#").last) } - DEVISE_ROUTES

    assert_empty offenders, <<~MSG
      These routes point at an action that is not one of the seven REST actions:
        #{offenders.sort.join("\n  ")}
    MSG
  end

  private
    def our_controllers
      Dir[CONTROLLER_ROOT.join("**/*_controller.rb")].sort.map do |file|
        file.delete_prefix("#{CONTROLLER_ROOT}/").delete_suffix(".rb").camelize.constantize
      end
    end
end
