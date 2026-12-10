require "test_helper"

module V1
  class TasksTest < ActionDispatch::IntegrationTest
    def register
      bootstrap_token(email: "tk@example.com", device_name: "d")
    end
    def auth(token) = { "Authorization" => "Bearer #{token}" }
    setup { @token = register }

    test "create a standalone task" do
      post "/v1/tasks", params: { task: { title: "Buy filament" } }, as: :json, headers: auth(@token)
      assert_response :created
      body = JSON.parse(response.body)
      assert_equal "Buy filament", body["title"]
      assert_equal "todo", body["status"]
    end

    test "create a task owned by an item" do
      post "/v1/items", params: { item: { title: "Bracket" } }, as: :json, headers: auth(@token)
      item_id = JSON.parse(response.body)["id"]
      post "/v1/tasks",
           params: { task: { title: "Print it", taskable_type: "Item", taskable_id: item_id } },
           as: :json, headers: auth(@token)
      assert_response :created
      assert_equal item_id, JSON.parse(response.body)["taskable_id"]
    end

    test "index lists tasks; open scope excludes done" do
      post "/v1/tasks", params: { task: { title: "A" } }, as: :json, headers: auth(@token)
      post "/v1/tasks", params: { task: { title: "B" } }, as: :json, headers: auth(@token)
      id_b = JSON.parse(response.body)["id"]
      patch "/v1/tasks/#{id_b}", params: { task: { status: "done" } }, as: :json, headers: auth(@token)
      get "/v1/tasks", params: { open: true }, headers: auth(@token)
      titles = JSON.parse(response.body)["tasks"].map { |t| t["title"] }
      assert_equal [ "A" ], titles
    end

    test "update can complete a task" do
      post "/v1/tasks", params: { task: { title: "X" } }, as: :json, headers: auth(@token)
      id = JSON.parse(response.body)["id"]
      patch "/v1/tasks/#{id}", params: { task: { status: "done" } }, as: :json, headers: auth(@token)
      assert_response :success
      assert_equal "done", JSON.parse(response.body)["status"]
      assert_not_nil JSON.parse(response.body)["completed_at"]
    end

    # A status off the list is the client's mistake, so it is a 422 that names the field, at the
    # create door and the update door alike, and the row is neither made nor changed. The whole
    # message, not a part of it: the status is refused once, so it is named once.
    test "an unknown status answers 422 naming the status, and writes nothing" do
      refusal = "Validation failed: Status is not included in the list"

      assert_no_difference -> { Task.count } do
        post "/v1/tasks", params: { task: { title: "Odd", status: "bogus" } }, as: :json, headers: auth(@token)
      end
      assert_response :unprocessable_entity
      assert_equal refusal, JSON.parse(response.body)["error"]

      post "/v1/tasks", params: { task: { title: "Kept" } }, as: :json, headers: auth(@token)
      id = JSON.parse(response.body)["id"]
      patch "/v1/tasks/#{id}", params: { task: { title: "Renamed", status: "bogus" } }, as: :json, headers: auth(@token)
      assert_response :unprocessable_entity
      assert_equal refusal, JSON.parse(response.body)["error"]
      assert_equal %w[Kept todo], Task.where(id: id).pick(:title, :status)
    end

    test "destroy removes a task" do
      post "/v1/tasks", params: { task: { title: "Doomed" } }, as: :json, headers: auth(@token)
      id = JSON.parse(response.body)["id"]
      delete "/v1/tasks/#{id}", headers: auth(@token)
      assert_response :no_content
    end

    test "cannot own a task with another user's item" do
      post "/v1/items", params: { item: { title: "Mine" } }, as: :json, headers: auth(@token)
      my_item = JSON.parse(response.body)["id"]
      # a second user
      other = bootstrap_token(email: "tk2@example.com", device_name: "d")
      # the other user tries to own a task with MY item
      post "/v1/tasks",
           params: { task: { title: "Sneaky", taskable_type: "Item", taskable_id: my_item } },
           as: :json, headers: { "Authorization" => "Bearer #{other}" }
      assert_response :unprocessable_entity
    end

    test "rejects an arbitrary taskable_type" do
      post "/v1/tasks",
           params: { task: { title: "Bad", taskable_type: "User", taskable_id: 1 } },
           as: :json, headers: auth(@token)
      assert_response :unprocessable_entity
    end
  end
end
