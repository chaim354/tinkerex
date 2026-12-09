require "application_system_test_case"

# THE PROJECT PANELS OF THE FOUR PLACES (2026-12-08, files/_project_groups): what only a browser
# shows. The request tests pin what the server draws from the cookie (file_places_test.rb,
# models_by_project_test.rb); these pin that the cookie gets WRITTEN — by a click on a panel's
# header and by the Expand all / Collapse all bar — and that the next visit honours it, per place.
#
# MUTATION-CHECKED, one per behaviour (this directory's README requires it):
#   - Dropping `this.write(closed)` from groups_controller.js#remember reddens test 1 at its cookie
#     wait: `the fold never reached the cookie`.
#   - Dropping `this.barTarget.hidden = false` from #connect reddens test 2 at its first click:
#     `Unable to find visible link or button "Collapse all"`.
#   - Dropping the cookie write from #setAll (leaving it to the panels' queued `toggle` events)
#     reddens test 2 at its first revisit: `expected not to find visible css
#     "details.group-panel[open]", found 3 matches`. The click and the next visit outran the events.
#   - One cookie for every place (`project_group_cookie` ignoring its scope) reddens test 1 at the
#     same wait, and the request tests' "drawn closed there and nowhere else" beside it.
class ProjectGroupsTest < ApplicationSystemTestCase
  setup do
    @root = use_fresh_share_library!
    @user = sign_in_as("groups@example.com")
    #   /lamp/        claimed by Lamp:  shade.lbrn2 (laser), front.svg (design)
    #   /arbor/       claimed by Arbor: arbor.lbrn2 (laser)
    #   /loose.lbrn2  in no project
    { "d-lamp" => "lamp", "d-arbor" => "arbor" }.each do |id, name|
      @user.nodes.create!(node_id: id, name:, kind: "dir", mtime: 1, size: 0)
    end
    @lamp = @user.maker_projects.create!(name: "Lamp").tap { |p| p.update_column(:folder_node_id, "d-lamp") }
    @arbor = @user.maker_projects.create!(name: "Arbor").tap { |p| p.update_column(:folder_node_id, "d-arbor") }
    [ [ "shade.lbrn2", "d-lamp" ], [ "front.svg", "d-lamp" ], [ "arbor.lbrn2", "d-arbor" ], [ "loose.lbrn2", nil ] ]
      .each_with_index do |(name, parent), i|
        @user.nodes.create!(node_id: "n-#{i}", name:, kind: "file", parent_node_id: parent,
                            mtime: (i + 1) * 1_000_000_000, size: 5)
      end
  end

  teardown do
    FileLayer.reset!
    FileUtils.remove_entry(@root) if @root&.exist?
  end

  def panel(project) = "details.group-panel[data-group-key='#{project ? project.id : 'none'}']"

  # nil until the script has written one (Selenium's own `cookie_named` raises instead).
  def closed_cookie(scope) = page.driver.browser.manage.all_cookies.find { |c| c[:name] == "groups_closed_#{scope}" }&.dig(:value)

  test "a project folded by its header stays folded on the next visit, on that place only" do
    visit files_place_path("laser")
    assert_selector "#{panel(@lamp)}[open]"

    # The count, not the project's name: the name is a link to the project.
    find("#{panel(@lamp)} > summary .muted").click
    assert_no_selector "#{panel(@lamp)}[open]"
    # The fold is written from the panel's `toggle` event, which the browser queues: wait for it,
    # as a person does in the moment between folding a panel and leaving the page.
    wait_until(message: "the fold never reached the cookie") { closed_cookie("laser") == @lamp.id.to_s }

    visit files_place_path("laser")
    assert_no_selector "#{panel(@lamp)}[open]"
    assert_selector "#{panel(@arbor)}[open]"
    assert_selector "#{panel(nil)}[open]"

    # Design holds Lamp too, and keeps it open: a fold belongs to the place it was made on.
    visit files_place_path("design")
    assert_selector "#{panel(@lamp)}[open]"
  end

  test "Collapse all and Expand all fold and open every project, and the next visit agrees" do
    visit files_place_path("laser")
    # Hidden in the HTML; the controller shows it once it can act on it.
    click_on "Collapse all"
    assert_no_selector "details.group-panel[open]"
    visit files_place_path("laser")
    assert_selector "details.group-panel", count: 3
    assert_no_selector "details.group-panel[open]"

    click_on "Expand all"
    assert_selector "details.group-panel[open]", count: 3
    visit files_place_path("laser")
    assert_selector "details.group-panel[open]", count: 3
    assert_equal "", closed_cookie("laser").to_s
  end
end
