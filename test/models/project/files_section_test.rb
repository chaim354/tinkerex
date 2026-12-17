require "test_helper"

# The Files section's one definition (Project::FilesSection over Project::FolderListing's
# #newest_by_group). Catalog rows only: the section reads `nodes` and never the port, so the folder
# is `project_folder_rows!` and every file a bare row.
class ProjectFilesSectionTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "pfs-#{SecureRandom.hex(4)}@example.com",
                         confirmed_at: Time.current, omniauth_signup: true)
    @project = @user.projects.create!(name: "Desk Lamp")
    @folder = project_folder_rows!(@user, @project)
  end

  def dir(name, parent)
    @user.nodes.create!(node_id: SecureRandom.uuid, name:, kind: "dir", parent_node_id: parent.node_id, mtime: 1, size: 0)
  end

  # `hours_ago` sets `updated_at` by update_columns, hours apart, so newest-first cannot be read
  # off creation order or name order by accident.
  def file(name, parent, hours_ago: 0)
    node = @user.nodes.create!(node_id: SecureRandom.uuid, name:, kind: "file", parent_node_id: parent.node_id,
                               mtime: 1, size: 1)
    node.update_columns(updated_at: hours_ago.hours.ago)
    node
  end

  def section(file_cap: Project::FolderListing::FILE_CAP, hidden: [])
    listing = Project::FolderListing.new(@user, @project.reload, file_cap:)
    Project::FilesSection.new(listing, hidden:)
  end

  def names(rows) = rows.map { |row| row.node.name }

  def count_queries(&block)
    n = 0
    counter = ->(*, payload) { n += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    n
  end

  test "a row holds its files newest first, whatever their names, and counts them all" do
    laser = dir("laser", @folder)
    # a-1.svg is the OLDEST and h-8.svg the newest: name order is the reverse of date order.
    8.times { |i| file("#{('a'.ord + i).chr}-#{i + 1}.svg", laser, hours_ago: 10 * (8 - i)) }

    row = section.folders.sole
    assert_equal %w[h-8.svg g-7.svg f-6.svg e-5.svg d-4.svg c-3.svg b-2.svg a-1.svg], names(row.rows)
    assert_equal 8, row.total
    assert_equal %w[h-8.svg g-7.svg f-6.svg e-5.svg d-4.svg], names(row.peek)
    assert_not row.cut?
  end

  test "a file in a nested folder is in its top folder's row, with its section, and in no other" do
    laser = dir("laser", @folder)
    tiles = dir("tiles", laser)
    dir("print", @folder).then { |print| file("bracket.stl", print) }
    deep = file("tile.svg", tiles)
    file("top.txt", @folder)

    s = section
    laser_row = s.folders.find { |folder| folder.name == "laser" }
    assert_equal [ deep.node_id ], laser_row.rows.map(&:node_id)
    assert_equal "laser/tiles", laser_row.rows.sole.section
    others = s.filled - [ laser_row ]
    assert_not_includes others.flat_map(&:rows).map(&:node_id), deep.node_id
    assert_equal 1, s.rows.count { |row| row.node_id == deep.node_id }
    assert_equal "", s.loose.rows.sole.section
  end

  test "a backup is in no row and in no total" do
    laser = dir("laser", @folder)
    file("lid.lbrn2", laser)
    file("lid_backup.lbrn2", laser)
    file("root_backup.lbrn2", @folder)

    s = section
    assert_equal %w[lid.lbrn2], names(s.rows)
    assert_equal 1, s.total
    assert_nil s.loose, "a root holding only a backup has no Loose row"
  end

  test "folders run most recently changed first, empty ones last by name; loose is nil with no root file" do
    old = dir("alpha", @folder)
    fresh = dir("beta", @folder)
    dir("zulu-empty", @folder)
    dir("omega-empty", @folder)
    file("a.stl", old, hours_ago: 30)
    file("b.stl", fresh, hours_ago: 2)

    s = section
    assert_equal %w[beta alpha omega-empty zulu-empty], s.folders.map(&:name)
    assert_nil s.loose
    assert_equal %w[beta alpha], s.filled.map(&:name)
  end

  test "hidden: removes a folder and its files from folders, rows and total, and never hides Loose" do
    shown = dir("shown", @folder)
    hidden = dir("hidden", @folder)
    file("keep.stl", shown)
    file("secret.stl", hidden)
    file("top.txt", @folder)

    s = section(hidden: [ hidden.node_id, @folder.node_id ])
    assert_equal %w[shown], s.folders.map(&:name)
    assert_equal %w[top.txt keep.stl], names(s.rows)
    assert_equal 2, s.total
    assert_not_nil s.loose, "the top of the folder is never hidden"
  end

  test "the cap is shared between rows, and a cut row still counts every file" do
    %w[one two].each do |name|
      folder = dir(name, @folder)
      10.times { |i| file("#{name}-#{i}.stl", folder, hours_ago: i) }
    end

    s = section(file_cap: 6)
    assert_equal [ 3, 3 ], s.folders.map { |folder| folder.rows.size }
    assert s.folders.all?(&:cut?)
    assert_equal [ 10, 10 ], s.folders.map(&:total)
    assert_equal 20, s.total
  end

  # A backup takes no tile, so it must take no share of the cap either: shared by the folder's whole
  # count, a folder of backups is handed slots it can never fill and the folder of files is cut.
  test "a folder holding only backups takes none of the cap from a folder of files" do
    parts = dir("parts", @folder)
    4.times { |i| file("part-#{i}.stl", parts, hours_ago: i) }
    rescued = dir("rescued", @folder)
    3.times { |i| file("cut-#{i}_backup.lbrn2", rescued, hours_ago: i) }

    row = section(file_cap: 4).folders.find { |folder| folder.name == "parts" }
    assert_equal 4, row.rows.size
    assert_not row.cut?
  end

  test "the section costs the same number of queries for 2 folders of 3 files and 6 folders of 12" do
    build = lambda do |folders, files|
      folders.times do |f|
        folder = dir("f#{SecureRandom.hex(3)}-#{f}", @folder)
        nested = dir("nested", folder)
        files.times { |i| file("#{i}.stl", i.even? ? folder : nested, hours_ago: i) }
      end
    end
    measure = -> { count_queries { section.rows } }

    build.call(2, 3)
    small = measure.call
    build.call(4, 12)
    large = measure.call
    assert_equal small, large, "the section's query count grew with folders and files (#{small} → #{large})"
  end
end
