require "test_helper"

# WHETHER A PROJECT STACKS VERSIONS (2026-11-24): the project's own choice when it made one, the
# owner's master default (Settings) when it did not. One method, so no panel reads a column.
class ProjectStackingTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "stk-#{SecureRandom.hex(4)}@example.com", confirmed_at: Time.current,
                         omniauth_signup: true)
    @project = @user.projects.create!(name: "Lamp")
  end

  test "a new account stacks, and a project with no choice of its own follows it" do
    assert @user.stack_versions, "on is the shipped default for every account"
    assert_nil @project.stack_versions
    assert @project.stacking?

    @user.update!(stack_versions: false)
    refute @project.reload.stacking?, "the master default decides while the project has no choice"
  end

  test "a project's own choice wins over the default either way" do
    @user.update!(stack_versions: false)
    @project.update!(stack_versions: true)
    assert @project.stacking?

    @user.update!(stack_versions: true)
    @project.update!(stack_versions: false)
    refute @project.reload.stacking?
  end

  # THE PAGE STACKS FROM THIS ONE ANSWER (Project::Hub#stacks asks it); the layout carries none.
  test "the page's stacks follow the answer, and the layout carries no stacking flag" do
    folder = project_folder_rows!(@user, @project)
    %w[lid\ v1.stl lid\ v2.stl].each do |name|
      @user.nodes.create!(node_id: SecureRandom.uuid, name:, kind: "file", parent_node_id: folder.node_id, mtime: 1, size: 1)
    end
    @project.update!(stack_versions: false)
    assert_empty @project.hub.stacks.stacks
    @project.update!(stack_versions: nil)
    assert_equal 1, @project.reload.hub.stacks.stacks.size, "nil follows the owner's default, which stacks"
    refute_respond_to @project.panel_layout, :stacked?
  end
end
