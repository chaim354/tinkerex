require "test_helper"

class ProjectTest < ActiveSupport::TestCase
  setup { @user = User.create!(email: "proj@example.com") }

  test "valid with a name" do
    project = @user.projects.build(name: "Smart Lamp")
    assert project.valid?
  end

  # ONE PROJECT PER FOLDER PER USER (tinkerex#281): the partial unique index, driven rather than
  # read. A NULL folder is not a claim and may repeat (the form path creates projects with none);
  # another user may claim the same node id, since ids are per library and never cross users.
  test "two projects cannot claim one folder for one user, while no folder and another user may" do
    @user.projects.create!(name: "A", folder_node_id: "d-x")
    assert_raises(ActiveRecord::RecordNotUnique) do
      @user.projects.create!(name: "B", folder_node_id: "d-x")
    end
    assert_nothing_raised { 2.times { |i| @user.projects.create!(name: "No folder #{i}") } }
    other = User.create!(email: "proj-other@example.com")
    assert_nothing_raised { other.projects.create!(name: "A", folder_node_id: "d-x") }
  end

  test "name is required" do
    project = @user.projects.build(name: nil)
    assert_not project.valid?
    assert_includes project.errors[:name], "can't be blank"
  end

  test "slug is auto-generated from the name on create" do
    project = @user.projects.create!(name: "Smart Lamp v2!")
    assert_equal "smart-lamp-v2", project.slug
  end

  test "explicit slug is respected and normalized" do
    project = @user.projects.create!(name: "Lamp", slug: "My Custom Slug")
    assert_equal "my-custom-slug", project.slug
  end

  test "slug is unique per user" do
    @user.projects.create!(name: "Lamp")
    dup = @user.projects.build(name: "Lamp")
    assert_not dup.valid?
    assert_includes dup.errors[:slug], "has already been taken"
  end

  test "same slug allowed for a different user" do
    @user.projects.create!(name: "Lamp")
    other = User.create!(email: "other@example.com")
    assert other.projects.build(name: "Lamp").valid?
  end

  test "status must be in the allowed set" do
    assert_not @user.projects.build(name: "x", status: "bogus").valid?
  end

  test "active lists the projects whose status is active and no others" do
    active = @user.projects.create!(name: "on the bench", status: "active")
    Project::STATUSES.without("active").each { |status| @user.projects.create!(name: status, status:) }

    assert_equal [ active.id ], @user.projects.active.pluck(:id)
  end

  test "defaults status to planning" do
    project = @user.projects.create!(name: "x")
    assert_equal "planning", project.status
  end

  test "archive! stamps archived_at and sets status archived" do
    project = @user.projects.create!(name: "x")
    project.archive!
    assert_equal "archived", project.status
    assert_not_nil project.archived_at
  end

  test "scoped to the user via the association" do
    @user.projects.create!(name: "mine")
    other = User.create!(email: "o2@example.com")
    other.projects.create!(name: "theirs")
    assert_equal [ "mine" ], @user.projects.pluck(:name)
  end

  test "archive! then unarchive! round-trips the lifecycle state" do
    project = @user.projects.create!(name: "Old Rig")

    project.archive!
    assert_equal "archived", project.status
    assert_not_nil project.archived_at

    project.unarchive!
    assert_equal "active", project.status
    assert_nil project.archived_at
  end

  # THE STAMP FOLLOWS THE STATUS FOR EVERY WRITER, because it is the model that keeps them in
  # step. Two columns record one fact, and each writer guarded the pair itself: #archive!, the
  # MCP tool's own copy, the web's stripped param and hidden select. The v1 API guarded nothing,
  # so "archived, never archived" and "active, archived last week" were both storable.
  test "a status that becomes archived is stamped, by a plain update" do
    project = @user.projects.create!(name: "x")

    project.update!(status: "archived")

    assert_not_nil project.reload.archived_at
  end

  test "a project created archived is stamped" do
    assert_not_nil @user.projects.create!(name: "x", status: "archived").reload.archived_at
  end

  test "leaving archived clears the stamp, whatever the next status" do
    (Project::STATUSES - %w[archived]).each do |status|
      project = @user.projects.create!(name: "x #{status}", status: "archived")

      project.update!(status:)

      assert_nil project.reload.archived_at, "still stamped after moving to #{status}"
    end
  end

  # STAMPED ONCE. The setup is three days old so that a stamp taken again at the save would be
  # out by days, not by a fraction of the same second (CLAUDE.md §15 on timestamps).
  test "an archived project keeps the moment it was archived through later saves" do
    project = travel_to(3.days.ago) { @user.projects.create!(name: "x", status: "archived") }
    archived = project.reload.archived_at

    project.update!(description: "shelved")
    project.archive!

    assert_equal archived, project.reload.archived_at
  end

  test "a stamp handed in beside a status that is not archived is not stored" do
    project = @user.projects.create!(name: "x", status: "active", archived_at: Time.current)
    assert_nil project.reload.archived_at

    project.update!(archived_at: Time.current)
    assert_nil project.reload.archived_at
  end

  test "a stamp handed in beside archived is the one kept" do
    moment = 2.days.ago.change(usec: 0)

    project = @user.projects.create!(name: "x", status: "archived", archived_at: moment)

    assert_equal moment, project.reload.archived_at
  end

  # A ROW WRITTEN BEFORE THE RULE EXISTED repairs itself the next time anything saves it.
  test "an archived row with no stamp gains one at its next save" do
    project = @user.projects.create!(name: "x", status: "archived")
    project.update_column(:archived_at, nil)

    project.reload.update!(description: "shelved")

    assert_not_nil project.reload.archived_at
  end

  test "a refused save changes neither the status nor the archive stamp" do
    project = @user.projects.create!(name: "x", status: "archived")

    assert_not project.update(status: "bogus")

    project.reload
    assert_equal "archived", project.status
    assert_not_nil project.archived_at
  end

  test "slugify normalizes a folder name" do
    assert_equal "desk-lamp", Project.slugify("Desk Lamp")
    assert_equal "desk-lamp", Project.slugify("  Desk--Lamp!  ")
    assert_equal "", Project.slugify("プロジェクト")
  end

  # THE SLUG MUST SURVIVE THE CALLBACK. #ensure_slug re-normalizes `slug.presence || name`, so a
  # de-duped slug handed in explicitly has to normalize to itself — otherwise the -2 is stripped
  # back off on save and the create raises anyway. (User#available_project_slug's own tests are in
  # test/models/user/project_filing_test.rb.)
  test "an explicitly supplied de-duped slug is stable through ensure_slug" do
    @user.projects.create!(name: "Desk Lamp")
    slug = @user.available_project_slug(from: "Desk Lamp")

    project = @user.projects.create!(name: "Desk Lamp", slug:)

    assert_equal "desk-lamp-2", project.slug
  end

  # THE FOLDER IS LOOKED UP IN THE OWNER'S LIBRARY, AND ONLY THERE. `folder_node_id` is a bare id,
  # unique within one user's nodes and no further, so another user's live directory can carry the
  # same one. Rows only: with a folder id set this is the lookup branch, which never reaches the
  # port.
  #
  # THE SECOND HALF IS THE ONE WITH TEETH. While both rows are live, which of them a lookup with no
  # owner on it returns is the database's choice (measured: the owner's, so the first assertion
  # passes either way). With the owner's folder in the trash theirs is the only live row under that
  # id, and it must read as "no folder", never as their folder.
  test "ensure_library_folder! answers the owner's folder, never another user's directory under the same id" do
    other = User.create!(email: "proj-folder-other@example.com")
    other.nodes.create!(node_id: "d-shared", name: "theirs", kind: "dir")
    mine = @user.nodes.create!(node_id: "d-shared", name: "mine", kind: "dir")
    project = @user.projects.create!(name: "Lamp", folder_node_id: "d-shared")

    assert_equal mine, project.ensure_library_folder!

    mine.update!(deleted: true)
    assert_nil project.ensure_library_folder!, "the owner's folder is in the trash, and theirs is not an answer"
    assert_equal "d-shared", project.reload.folder_node_id, "and nothing was minted in its place"
  end

  # THE WEB FORM'S BEHAVIOUR IS DELIBERATELY UNCHANGED. A human typing a duplicate name SHOULD be
  # told; only the sweep gets the import treatment. This is the guard that Task 2's refactor did
  # not quietly turn #ensure_slug into a de-duper.
  test "a duplicate name still fails validation when no slug is supplied" do
    @user.projects.create!(name: "Desk Lamp")

    duplicate = @user.projects.new(name: "Desk Lamp")

    refute_predicate duplicate, :valid?
    assert_includes duplicate.errors[:slug], "has already been taken"
  end

  test "a new project has no overrides and the default panel list" do
    project = @user.projects.create!(name: "Fresh")

    assert_nil project[:panels]
    assert_equal Project::PANELS, project.visible_panels
  end

  # FOLDER PANELS (2026-09-08; spec decision 3). The model's whole job is to THREAD `folders:`
  # through to Project::PanelLayout.layout_for — the layout RULES are pinned in
  # project/panel_layout_test.rb — and the `[]` default is what keeps every caller that holds no listing
  # (the chooser before it builds one) on the page it already had.
  test "panel_layout threads the folders it is given, and with none reads the fixed keys alone" do
    project = @user.projects.create!(name: "Threaded",
                                           panels: { "widths" => { "folder:d-fw" => "half" } })

    assert_equal Project::PANELS, project.visible_panels
    assert_equal({}, project.panel_layout.widths, "with no folders, a folder key is not in the vocabulary")

    folders = [ [ "d-fw", true ] ]
    layout = project.panel_layout(folders:)

    # The folder is spliced between Files and the Log; the README leads them all (2026-11-05).
    assert_equal [ "readme", "attachments", "folder:d-fw", "build_log" ], layout.order.first(4)
    assert_equal "half", layout.width_for("folder:d-fw"), "the stored width, not a working tree's full default"
    assert_includes project.visible_panels(folders:), "folder:d-fw"
  end

  # A DERIVED COVER IS A GUESS; A CHOSEN COVER IS AN ANSWER. Asserted through #cover_node_id (the
  # reader every card, the hero and the public page use), not through #derived_cover_node_id,
  # because the ordering of those two is the rule. The model is attached FIRST, so a derivation that
  # fell back to position, or preferred models as a print project once did, picks the wrong file.
  test "a print-style project derives the image as its cover, and a chosen cover still wins" do
    project = @user.projects.create!(name: "Bracket")
    %w[img mdl].each { |id| @user.nodes.create!(node_id: id, name: "#{id}.bin", kind: "file") }
    project.file_attachments.create!(user: @user, node_id: "mdl", role: "model", position: 0)
    project.file_attachments.create!(user: @user, node_id: "img", role: "image", position: 1)

    assert_equal "img", project.cover_node_id

    project.update!(cover_node_id: "mdl")
    assert_equal "mdl", project.reload.cover_node_id
  end

  test "with no image, the derived cover is the model ahead of any other file" do
    project = @user.projects.create!(name: "Tray")
    %w[doc mdl].each { |id| @user.nodes.create!(node_id: id, name: "#{id}.bin", kind: "file") }
    project.file_attachments.create!(user: @user, node_id: "doc", role: "document", position: 0)
    project.file_attachments.create!(user: @user, node_id: "mdl", role: "model", position: 1)

    assert_equal "mdl", project.cover_node_id
  end

  # THE READ IS TOTAL, like `panels`: the column is JSON nothing validates, so a console or a
  # migration can store anything. A Hash, a number or nil must read as a list of ids, never raise.
  test "hidden_folder_ids reads nil, a Hash and a non-string member as a list of string ids" do
    project = @user.projects.create!(name: "Lamp")

    project.update_column(:hidden_folder_ids, nil)
    assert_equal [], project.reload.hidden_folder_ids
    project.update_column(:hidden_folder_ids, { "folder" => "abc" })
    assert_equal [], project.reload.hidden_folder_ids
    project.update_column(:hidden_folder_ids, [ "abc", 7, nil ])
    assert_equal %w[abc], project.reload.hidden_folder_ids
    assert project.folder_hidden?("abc")
    assert_not project.folder_hidden?("7")
  end

  # The checklist sends an empty first value so unticking every box clears the list; that blank,
  # a repeated id and a list past the cap must not reach the column.
  test "hidden_folder_ids= drops blanks and duplicates and keeps at most the cap" do
    project = @user.projects.create!(name: "Lamp", hidden_folder_ids: [ "", "abc", "abc", nil, "def" ])
    assert_equal %w[abc def], project.reload.hidden_folder_ids

    project.update!(hidden_folder_ids: [ "" ])
    assert_equal [], project.reload.hidden_folder_ids

    many = (1..(Project::HIDDEN_FOLDER_CAP + 5)).map { |i| "d-#{i}" }
    project.update!(hidden_folder_ids: many)
    assert_equal many.first(Project::HIDDEN_FOLDER_CAP), project.reload.hidden_folder_ids
  end
end
