require "application_system_test_case"

# "SHOW ALL" IS A NATIVE <details> (projects/_files_row): a Files row shows its five newest files,
# and pressing "Show all N" shows the rest in place, under them, with no script and no request; the
# control then reads "Show fewer". The swap of the two labels is CSS on `[open]`
# (pages/projects.css), which only a browser applies, so only a browser can see it.
#
# ROWS ONLY, NEVER THE PORT (project_folder_rows!): the page reads `nodes`.
class ProjectFilesRowsTest < ApplicationSystemTestCase
  setup do
    @root = use_fresh_share_library!
    @user = sign_in_as("files-rows@example.com")
  end

  test "pressing Show all reveals the sixth tile, and the control reads Show fewer" do
    project = @user.projects.create!(name: "Rows")
    folder = project_folder_rows!(@user, project)
    parts = create_node!(@user, node_id: SecureRandom.uuid, name: "parts", kind: "dir",
                                parent_node_id: folder.node_id, mtime: 1, size: 0)
    # NAME ORDER IS THE REVERSE OF DATE ORDER: p0 is the oldest, so it is the sixth tile.
    6.times do |i|
      create_node!(@user, node_id: "p-#{i}", name: "p#{i}.stl", kind: "file", parent_node_id: parts.node_id,
                          mtime: 1, size: 1).update_columns(updated_at: (6 - i).hours.ago)
    end

    visit project_path(project)
    row = ".files-row[data-folder='#{parts.node_id}']"
    assert_selector "#{row} .grid-name", text: "p5.stl"
    assert_no_selector "#{row} .grid-name", text: "p0.stl"
    assert_selector "#{row} summary", text: "Show all 6"
    assert_no_selector "#{row} summary", text: "Show fewer"

    find("#{row} summary").click

    assert_selector "#{row} details.files-row-more[open] .grid-name", text: "p0.stl"
    assert_selector "#{row} summary", text: "Show fewer"
    assert_no_selector "#{row} summary", text: "Show all 6"
    assert_no_console_errors
  end
end
