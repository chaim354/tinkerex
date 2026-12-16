require "test_helper"

module Web
  # A SHELF ON A PROJECT PAGE (2026-10-20; spec Part 3, 3d). A group's folder panels sit together
  # under one full-width heading.
  #
  # PORT-FREE: every row is a bare `nodes.create!` under `project_folder_rows!`, so this reads the
  # same on share, s3 and chunk_remote. Each folder holds one file so its panel draws its tiles
  # rather than the quiet "Empty folder." line.
  class ProjectShelvesTest < ActionDispatch::IntegrationTest
    PASSWORD = "correct horse battery staple".freeze

    setup do
      @user = User.create!(email: "ps-#{SecureRandom.hex(4)}@example.com",
                           password: PASSWORD, confirmed_at: Time.current)
      sign_in_web!(@user, password: PASSWORD)
      @project = @user.projects.create!(name: "Rig")
      folder = project_folder_rows!(@user, @project)
      # DISK ORDER IS cnc, docs, laser. The grouped arrangement reads docs, cnc, laser, so the
      # order assertions below differ from what an ungrouped page would show.
      %w[cnc docs laser].each do |name|
        @user.nodes.create!(node_id: "d-#{name}", name:, kind: "dir", parent_node_id: folder.node_id)
        @user.nodes.create!(node_id: "f-#{name}", name: "#{name}.txt", kind: "file", parent_node_id: "d-#{name}",
                            size: 10, mtime: 1_000_000_000)
      end
      @group = @user.shelf_groups.create!(name: "Fabrication", position: 0)
      @user.shelves.create!(name: "laser", shelf_group: @group)
      @user.shelves.create!(name: "cnc", shelf_group: @group)
      @user.shelves.create!(name: "docs")
    end

    def folder_key(node_id) = Project::PanelLayout.folder_key(node_id)

    # One grid's children, in order: a heading reads `head:<text>`, a folder panel its folder's
    # name, anything else its section's id — so the sibling order is what the assertion compares.
    def sequence(grid)
      grid.element_children.map do |child|
        if child.matches?(".shelf-group-head") then "head:#{child.text.strip}"
        elsif (section = child.at_css("section.folder-panel")) then section.at_css(".panel-head h2").text.strip
        else child.at_css("section")&.[]("id") || child.name
        end
      end
    end

    test "a group's folder panels sit under one heading" do
      get project_path(@project)

      assert_response :success
      heads = css_select(".project-panels > .shelf-group-head").map { |h| h.text.strip }
      assert_equal [ "Fabrication" ], heads
      grids = css_select(".project-panels")
      assert_equal 1, grids.size, "no tab, so the no-tabs branch's one grid"
      seq = sequence(grids.first)
      at = seq.index("head:Fabrication")
      assert_equal %w[cnc laser], seq[at + 1, 2], "the heading is immediately followed by the group's two panels"
      assert_operator seq.index("docs"), :<, at, "an ungrouped folder reads before the group"
    end

    test "no heading when no shelf is grouped" do
      @group.destroy! # nullifies: its shelves stay, ungrouped

      get project_path(@project)

      assert_select ".shelf-group-head", count: 0
      assert_select "section.folder-panel", 3, "the folder panels themselves still render"
    end

    # THE TABS BRANCH DRAWS THE HEADING INSIDE THE PANE'S OWN GRID: each grid is a separate run, so
    # a group is headed where its panels are, and the top grid (docs alone) has none.
    test "a group inside a tab is headed inside that tab's grid" do
      tab = "tab:#{'a' * 12}"
      @project.update!(panels: { "order" => [ "attachments", folder_key("d-docs"), tab,
                                              folder_key("d-cnc"), folder_key("d-laser") ],
                                 "titles" => { tab => "Fab" } })

      get project_path(@project)

      assert_select ".shelf-group-head", 1
      grid = css_select(".tab-pane .project-panels").first
      assert_equal [ "head:Fabrication", "cnc", "laser" ], sequence(grid).first(3)
    end
  end
end
