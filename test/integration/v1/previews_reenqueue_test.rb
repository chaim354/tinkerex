require "test_helper"

module V1
  # Behavioral gaps in PreviewsController#create's re-enqueue logic:
  #   - re-POSTing a FAILED preview resets it to pending and re-enqueues the job.
  #   - re-POSTing a READY/processing preview does NOT reset or re-enqueue (idempotent).
  class PreviewsReenqueueTest < ActionDispatch::IntegrationTest
    setup do
      @token = bootstrap_token(email: "reenq@example.com", device_name: "laptop")
      @user  = User.find_by(email: "reenq@example.com")
    end
    def auth(t) = { "Authorization" => "Bearer #{t}" }

    test "re-POSTing a failed preview resets it to pending and re-enqueues the render" do
      preview = @user.previews.create!(node_id: "n.svg", version_id: "v1",
                                             kind: "thumbnail", status: "failed",
                                             error: "boom")

      assert_enqueued_with(job: ::GeneratePreviewJob) do
        post "/v1/previews",
             params: { preview: { node_id: "n.svg", version_id: "v1", kind: "thumbnail" } },
             as: :json, headers: auth(@token)
      end

      assert_response :ok # existing record => not :created
      assert_equal "pending", preview.reload.status
      assert_equal 1, @user.previews.where(node_id: "n.svg").count
    end

    test "re-POSTing a READY preview does NOT reset status or enqueue a job" do
      # AT THE RENDERER'S CURRENT REVISION, read rather than defaulted: a row left at the column's
      # default 1 went stale the day `Svg::THUMBNAIL_REVISION` moved past it, and a stale row
      # re-enqueues by design — the thing this test asserts does not happen to a CURRENT one.
      preview = @user.previews.create!(node_id: "ok.svg", version_id: "v1",
                                             kind: "thumbnail", status: "ready",
                                             renderer_revision: ::Previews::Enqueue.revision_for_name("ok.svg", "thumbnail"))

      assert_no_enqueued_jobs(only: ::GeneratePreviewJob) do
        post "/v1/previews",
             params: { preview: { node_id: "ok.svg", version_id: "v1", kind: "thumbnail" } },
             as: :json, headers: auth(@token)
      end

      assert_response :ok
      assert_equal "ready", preview.reload.status
    end

    test "re-POSTing an unsupported preview is left terminal (no reset, no enqueue)" do
      preview = @user.previews.create!(node_id: "x.sldprt", version_id: "v1",
                                             kind: "thumbnail", status: "unsupported",
                                             error: "no renderer")

      assert_no_enqueued_jobs(only: ::GeneratePreviewJob) do
        post "/v1/previews",
             params: { preview: { node_id: "x.sldprt", version_id: "v1", kind: "thumbnail" } },
             as: :json, headers: auth(@token)
      end

      assert_response :ok
      assert_equal "unsupported", preview.reload.status
    end
  end
end
