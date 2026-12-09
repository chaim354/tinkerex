require "test_helper"

module V1
  # The API's resources live at /v1/<resource>. They used to live at /v1/maker/<resource>, and an
  # installed desktop client still asks there, so the old paths answer from the same controllers
  # until a client release on the new paths has shipped (config/routes.rb).
  class LegacyMakerPathsTest < ActionDispatch::IntegrationTest
    def auth(token) = { "Authorization" => "Bearer #{token}" }
    setup { @token = bootstrap_token(email: "legacy@example.com", device_name: "d") }

    test "every /v1 resource route has a twin under /v1/maker on the same controller and action" do
      routes = Rails.application.routes.routes.filter_map do |route|
        path = route.path.spec.to_s
        [ route.verb, path, route.defaults.values_at(:controller, :action) ] if path.start_with?("/v1/")
      end
      legacy, current = routes.partition { |_, path, _| path.start_with?("/v1/maker/") }
      assert_operator legacy.size, :>, 50, "the scan found too few legacy routes to mean anything"

      expected = legacy.map { |verb, path, target| [ verb, path.sub("/v1/maker/", "/v1/"), target ] }
      missing = expected - current
      assert_empty missing, "legacy routes with no /v1 twin on the same action:\n  #{missing.map(&:inspect).join("\n  ")}"

      # And the other direction: nothing reachable at /v1/<resource> is missing from the old paths,
      # apart from the device and test-user endpoints, which never lived under /v1/maker.
      never_legacy = %r{\A/v1/(devices|test)\b}
      unmatched = current.reject { |_, path, _| path.match?(never_legacy) } - expected
      assert_empty unmatched, "/v1 routes with no legacy twin:\n  #{unmatched.map(&:inspect).join("\n  ")}"
    end

    test "a request to an old path is answered exactly as the new path answers it" do
      post "/v1/maker/projects", params: { project: { name: "Lamp" } }, as: :json, headers: auth(@token)
      assert_response :created
      slug = JSON.parse(response.body).fetch("slug")

      get "/v1/maker/projects", headers: auth(@token)
      assert_response :success
      old_body = response.body

      get "/v1/projects", headers: auth(@token)
      assert_response :success
      assert_equal old_body, response.body
      assert_includes JSON.parse(response.body).to_s, slug
    end

    test "an old path still requires the device token" do
      get "/v1/maker/projects"
      assert_response :unauthorized
    end

    test "a task owner named the old way is accepted and answered the new way" do
      post "/v1/items", params: { item: { title: "Bracket" } }, as: :json, headers: auth(@token)
      item_id = JSON.parse(response.body).fetch("id")

      post "/v1/maker/tasks",
           params: { task: { title: "Print it", taskable_type: "Maker::Item", taskable_id: item_id } },
           as: :json, headers: auth(@token)
      assert_response :created
      body = JSON.parse(response.body)
      assert_equal "Item", body["taskable_type"]
      assert_equal item_id, body["taskable_id"]
      assert_equal Item.find(item_id), Task.find(body["id"]).taskable
    end
  end
end
