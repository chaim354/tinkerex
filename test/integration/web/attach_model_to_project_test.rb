require "test_helper"

module Web
  # ATTACH A MODEL TO A PROJECT FROM THE MODEL'S PAGE (2026-10-21; docs/superpowers/specs/
  # 2026-10-20-attach-model-to-project-design.md): Models::ProjectsController (attach, detach). Runs
  # on the ambient backend: nothing here touches the port — a bundle attach writes rows only.
  class AttachModelToProjectTest < ActionDispatch::IntegrationTest
    setup do
      @user = sign_in_web!(User.create!(email: "amp-#{SecureRandom.hex(4)}@example.com",
                                        password: WEB_PASSWORD, confirmed_at: Time.current))
      @project = @user.projects.create!(name: "Desk Lamp")
      @model = @user.models.create!(title: "Shade", origin: "import")
      file("n-stl", "shade.stl")
      file("n-pdf", "howto.pdf")
      %w[n-stl n-pdf].each { |id| @model.file_attachments.create!(user: @user, node_id: id, role: "other") }
    end

    teardown { FileLayer.reset! }

    def file(node_id, name) = @user.nodes.create!(node_id:, name:, kind: "file", mtime: 1, size: 1)

    def node_ids(project = @project) = project.file_attachments.reload.pluck(:node_id).sort

    # THE REFERER IS NOT THE FALLBACK (model_path), so "went back" and "fell back" are told apart.
    test "attach links every file of the model and goes back where it came from" do
      post model_projects_path(@model), params: { project_id: @project.slug },
                                        headers: { "HTTP_REFERER" => "http://www.example.com#{files_path}" }

      assert_redirected_to files_path
      assert_equal "Attached Shade to Desk Lamp.", flash[:notice]
      assert_equal %w[n-pdf n-stl], node_ids
    end

    test "a foreign-host referer falls back to the model, never off-site" do
      post model_projects_path(@model), params: { project_id: @project.slug },
                                        headers: { "HTTP_REFERER" => "http://evil.example/x" }

      assert_redirected_to model_path(@model)
    end

    test "attaching twice says so and adds nothing" do
      2.times { post model_projects_path(@model), params: { project_id: @project.slug } }

      assert_equal "Shade is already in Desk Lamp.", flash[:notice]
      assert_equal %w[n-pdf n-stl], node_ids
    end

    test "a model with no live files is refused" do
      empty = @user.models.create!(title: "Empty", origin: "import")

      post model_projects_path(empty), params: { project_id: @project.slug }

      assert_equal "That model has no files to attach.", flash[:alert]
      assert_empty node_ids
    end

    # ONLY AN AUTO MODEL IS DISMISSED (an import is destroyed), and it keeps its file rows: the
    # refusal is the dismissal's, not the empty-model one's.
    test "a model removed from the catalog is refused and attaches nothing" do
      file("n-gear", "gear.stl")
      gear = @user.models.create!(title: "Gear", origin: "auto", auto_node_id: "n-gear", dismissed_at: Time.current)
      gear.file_attachments.create!(user: @user, node_id: "n-gear", role: "model")

      post model_projects_path(gear), params: { project_id: @project.slug }

      assert_redirected_to model_path(gear)
      assert_equal "Gear was removed from the catalog, so it can't be attached.", flash[:alert]
      assert_empty node_ids
    end

    test "an archived project is refused" do
      @project.update!(status: "archived")

      post model_projects_path(@model), params: { project_id: @project.slug }

      assert_match "archived", flash[:alert]
      assert_empty node_ids
    end

    test "detach removes only this project's rows for this model's files" do
      file("n-own", "own.txt")
      @project.file_attachments.create!(user: @user, node_id: "n-own", role: "other")
      other = @user.projects.create!(name: "Other")
      Project::Attacher.new(@project).attach_model(@model)
      Project::Attacher.new(other).attach_model(@model)

      delete model_project_path(@model, @project)

      assert_redirected_to project_path(@project)
      assert_equal "Detached Shade from Desk Lamp.", flash[:notice]
      assert_equal %w[n-own], node_ids
      assert_equal %w[n-pdf n-stl], node_ids(other)
      assert_equal 2, @model.file_attachments.count
      assert @user.nodes.present.exists?(node_id: "n-stl")
    end

    # PINS `attachable_type` IN #destroy. Ids are per-table, so a project and a model sharing one is
    # ordinary; forcing it here makes the case deterministic rather than an accident of fixture order.
    test "detach leaves the model's own rows alone when a project shares the model's id" do
      twin_id = [ Project.maximum(:id), Model.maximum(:id) ].max + 1
      twin = @user.projects.create!(name: "Twin").tap { |p| p.update_column(:id, twin_id) }
      model = @user.models.create!(title: "Twin Shade", origin: "import").tap { |m| m.update_column(:id, twin_id) }
      file("n-twin", "twin.stl")
      model.file_attachments.create!(user: @user, node_id: "n-twin", role: "model")
      Project::Attacher.new(twin).attach_model(model)
      assert_equal twin.id, model.id

      delete model_project_path(model, twin)

      assert_empty node_ids(twin)
      assert_equal %w[n-twin], model.file_attachments.reload.pluck(:node_id)
    end

    # A SHARED FILE IS ITS OWNER'S LINK (Project::Attacher.owners_by_node, the oldest model row per
    # file). @model is the older row on n-stl, so the project's n-stl row is @model's link; detaching
    # the newer model must not take it. Mutation-checked: #destroy over ALL of the model's node ids
    # leaves only n-pdf here, and this goes red.
    test "detach leaves a shared file's row to the older model that owns it" do
      file("n-arm", "arm.stl")
      newer = @user.models.create!(title: "Arm", origin: "import")
      %w[n-stl n-arm].each { |id| newer.file_attachments.create!(user: @user, node_id: id, role: "model") }
      Project::Attacher.new(@project).attach_model(@model)
      Project::Attacher.new(@project).attach_model(newer)
      assert_equal %w[n-arm n-pdf n-stl], node_ids

      delete model_project_path(newer, @project)

      assert_equal "Detached Arm from Desk Lamp.", flash[:notice]
      assert_equal %w[n-pdf n-stl], node_ids
    end

    test "detaching a model that is not in the project says so" do
      delete model_project_path(@model, @project)

      assert_redirected_to project_path(@project)
      assert_equal "Shade wasn't in Desk Lamp.", flash[:notice]
    end

    test "another user's model or project is a 404 and attaches nothing" do
      stranger = User.create!(email: "amp-stranger-#{SecureRandom.hex(4)}@example.com",
                              password: WEB_PASSWORD, confirmed_at: Time.current)
      their_model = stranger.models.create!(title: "Theirs", origin: "import")
      their_project = stranger.projects.create!(name: "Theirs")

      post model_projects_path(their_model), params: { project_id: @project.slug }
      assert_response :not_found
      post model_projects_path(@model), params: { project_id: their_project.slug }
      assert_response :not_found
      assert_empty node_ids(their_project)
      delete model_project_path(@model, their_project)
      assert_response :not_found
      assert_empty node_ids
    end
  end
end
