require "test_helper"

# Library::Listing as a caller holds it: which shape `.for` answers, what it makes of raw request
# input, and what its readers answer. What the Files page draws from one is pinned in
# test/integration/web (files_pagination_test.rb, files_sort_test.rb, files_type_filter_test.rb,
# files_selection_test.rb, version_stacks_pages_test.rb, page_query_budget_test.rb).
#
# Catalog rows on a fresh share library, as those suites build them: every reader here answers from
# `nodes`, and the pin puts all three backend legs on one adapter, so the one port call a listing
# makes (`stat_all`, which two tests wrap) is made of the same object on each.
class Library::ListingTest < ActiveSupport::TestCase
  READERS = %i[nodes figures info_by_node note_counts thumb_by_node ext_facets].freeze

  setup do
    use_fresh_share_library!
    @user = account("listing")
  end

  def account(tag)
    User.create!(email: "#{tag}-#{SecureRandom.hex(4)}@example.com", confirmed_at: Time.current,
                 omniauth_signup: true)
  end

  def file(name, parent = nil, user: @user, **attrs)
    user.nodes.create!(node_id: "n-#{name}", name:, kind: "file", parent_node_id: parent, mtime: 1,
                       size: 10, **attrs)
  end

  def dir(node_id, name, parent = nil, user: @user)
    user.nodes.create!(node_id:, name:, kind: "dir", parent_node_id: parent, mtime: 1, size: 0)
  end

  def listing(**options) = Library::Listing.for(@user, **options)

  def names(held) = held.nodes.map(&:name)

  # --- the shape -----------------------------------------------------------------------------

  test ".for answers the flat shape for a type filter or a search and the folder shape otherwise" do
    assert_instance_of Library::Listing::InFolder, listing
    assert_instance_of Library::Listing::InFolder, listing(exts: [], query: nil)
    assert_instance_of Library::Listing::InFolder, listing(query: ""), "a blank query is no search"

    assert_instance_of Library::Listing::Flat, listing(exts: %w[stl])
    assert_instance_of Library::Listing::Flat, listing(query: "leg")
    assert_instance_of Library::Listing::Flat, listing(exts: %w[stl], query: "leg")
  end

  test "the flat shape ignores the folder it was asked from" do
    cad = dir("d-cad", "cad")
    file("deep.stl", cad.node_id)
    file("root.stl")

    flat = listing(exts: %w[stl], folder_id: cad.node_id)
    assert_nil flat.folder
    assert_equal %w[deep.stl root.stl], names(flat), "a filter is asked of the whole library"
    # The same id does name a folder, so the nil above is the shape's answer and not a dead fixture.
    assert_equal cad, listing(folder_id: cad.node_id).folder
  end

  # --- the folder ----------------------------------------------------------------------------

  test "the folder shape accepts only a live dir of this user's, and anything else is the library root" do
    cad = dir("d-cad", "cad")
    file("inside.stl", cad.node_id)
    loose = file("root.stl")
    dir("d-dead", "dead").update!(deleted: true)
    dir("d-theirs", "theirs", user: account("listing-other"))

    inside = listing(folder_id: cad.node_id)
    assert_equal cad, inside.folder
    assert_equal %w[inside.stl], names(inside)

    # The last two are what Rack makes of `?folder[]=d-cad` and `?folder[a]=d-cad`. Each names the
    # real dir, so only the String check keeps it out; without it the second cannot be cast at all.
    { "another user's dir" => "d-theirs", "a file" => loose.node_id, "a tombstoned dir" => "d-dead",
      "a blank string" => "", "an unknown id" => "no-such-node", "an Array" => [ cad.node_id ],
      "a Parameters" => ActionController::Parameters.new(a: cad.node_id) }.each do |what, id|
      root = listing(folder_id: id)
      assert_nil root.folder, "#{what} was accepted as a folder"
      assert_equal %w[root.stl cad], names(root), "#{what} must list the root's children"
    end
  end

  # --- the selection -------------------------------------------------------------------------

  test "the selection is the requested id only when it names a file among the listed rows" do
    legs = dir("d-legs", "legs")
    leg = file("leg.stl", legs.node_id)
    feet = dir("d-feet", "feet", legs.node_id)
    side = file("side.stl")
    # Filed under the same parent id, so nothing but the scoping to this user keeps it off this listing.
    theirs = file("theirs.stl", legs.node_id, user: account("listing-other"))

    assert_equal leg.node_id, listing(folder_id: legs.node_id, selected: leg.node_id).selected

    { "a folder in the listing" => feet.node_id, "a file in another folder" => side.node_id,
      "another user's file" => theirs.node_id, "an Array" => [ leg.node_id ],
      "nothing" => nil }.each do |what, requested|
      assert_nil listing(folder_id: legs.node_id, selected: requested).selected, "#{what} was honoured"
    end
  end

  # --- the page ------------------------------------------------------------------------------

  test "a paged folder clamps whatever page it is asked for onto a real one" do
    %w[e d c b a].each { |stem| file("#{stem}.stl") }

    with_const(Library::Listing, :FOLDER_PAGE, 2) do
      assert_equal 3, listing.pages
      assert_equal 2, listing(page: "2").page, "a real page is taken as asked"

      { "0" => 1, "-3" => 1, "999" => 3, "abc" => 1, [ "2" ] => 1, nil => 1 }.each do |raw, landed|
        asked = listing(page: raw)
        assert_equal landed, asked.page, "page: #{raw.inspect}"
        assert_not_empty asked.nodes, "page: #{raw.inspect} rendered blank"
      end
    end
  end

  test "a folder sorted by type or by modified is one page, whatever page is asked for" do
    %w[e d c b a].each { |stem| file("#{stem}.stl") }

    with_const(Library::Listing, :FOLDER_PAGE, 2) do
      assert_predicate listing(page: "2"), :paged?, "the name sort pages, or the rest proves nothing"

      %w[type modified].each do |sort|
        whole = listing(sort:, page: "2")
        assert_not_predicate whole, :paged?, "#{sort} was paged"
        assert_equal [ 1, 1 ], [ whole.pages, whole.page ], sort
        assert_equal 5, whole.nodes.size, "#{sort} must load the whole folder"
      end
    end
  end

  # Created out of name order, in mixed case, with the directories first and named to sort before
  # every file: creation order, byte order and a name order that forgot "directories last" would
  # each put a different row at the top of page one.
  test "each page holds the next rows in name order with directories last, and no row twice" do
    dir("d-ab", "ab-dir")
    dir("d-aa", "aa-dir")
    %w[delta.stl Bravo.stl echo.stl alpha.stl Charlie.stl].each { |name| file(name) }

    with_const(Library::Listing, :FOLDER_PAGE, 3) do
      pages = (1..3).map { |page| listing(page: page.to_s) }

      assert_equal %w[alpha.stl Bravo.stl Charlie.stl], names(pages[0])
      assert_equal %w[delta.stl echo.stl aa-dir], names(pages[1])
      assert_equal %w[ab-dir], names(pages[2])
      pages.each do |page|
        assert_equal 7, page.child_count, "the count is the folder's, not the page's"
        assert_equal 3, page.pages
      end
      ids = pages.flat_map { |page| page.nodes.map(&:node_id) }
      assert_equal ids.uniq, ids, "a row appeared on two pages"
    end
  end

  # --- the flat cap --------------------------------------------------------------------------

  test "a flat listing past its cap says so, counts every match and names each row's folder" do
    dir("d-cad", "cad")
    dir("d-sub", "sub", "d-cad")
    file("c.stl", "d-sub")
    file("a.stl")
    file("d.stl")
    file("b.stl", "d-cad")
    file("notes.pdf")

    with_const(Library::Listing, :FLAT_LIMIT, 3) do
      flat = listing(exts: %w[stl])
      assert_equal 4, flat.match_count, "the count is every match, not the rows that fit"
      assert_predicate flat, :truncated?
      assert_equal %w[a.stl b.stl c.stl], names(flat), "the cap keeps the first rows of the sort"
      assert_equal({ "n-a.stl" => "", "n-b.stl" => "cad", "n-c.stl" => "cad/sub" }, flat.folder_paths)
    end

    whole = listing(exts: %w[stl])
    assert_not_predicate whole, :truncated?, "under the cap nothing was cut"
    assert_equal 4, whole.nodes.size
  end

  # --- a row the port does not answer for ----------------------------------------------------

  test "a row the port does not answer for is dropped from everything the page draws" do
    gone = file("a.stl")
    kept = file("b.stl")

    without_port_answer_for(gone) do
      drawn = listing
      assert_equal [ kept.node_id ], drawn.nodes.map(&:node_id)
      assert_equal [ kept.node_id ], drawn.node_by_id.keys
      assert_equal [ kept.node_id ], drawn.figures
    end
  end

  # `bracket v2.stl` is the member a paged folder's query leaves out and fetches beside its rows
  # (the stack's first name stays in the query and stands for it), so the filter on `nodes` never
  # sees it: only the stack's own check keeps it off the page.
  test "a stack whose folded member the port does not answer for is drawn as its surviving files" do
    first = file("bracket v1.stl")
    second = file("bracket v2.stl")
    alone = file("zebra.stl")

    stacked = listing.figures
    assert_equal [ first.node_id, second.node_id ], stacked.first.node_ids.sort, "the two must stack"
    assert_equal [ alone.node_id ], stacked.drop(1)

    without_port_answer_for(second) do
      drawn = listing
      assert_equal [ first.node_id, alone.node_id ], drawn.figures
      assert_equal [ first.node_id, alone.node_id ], drawn.node_by_id.keys
    end
  end

  # --- memoisation ---------------------------------------------------------------------------

  # Identity as well as the query count: `nodes` and `figures` are built from rows the listing
  # already holds, so rebuilding either issues no SQL and only the object can show it.
  test "every reader is memoised: asked again it issues no query and answers the same object" do
    cad = dir("d-cad", "cad")
    file("b.stl", cad.node_id)
    file("a.stl", cad.node_id)

    { "the folder shape" => listing(folder_id: cad.node_id),
      "the flat shape" => listing(exts: %w[stl]) }.each do |shape, held|
      first = nil
      cost = queries_during { first = READERS.index_with { |reader| held.public_send(reader) } }
      assert_not_empty cost, "#{shape} read nothing the first time, so a second read proves nothing"

      again = nil
      repeated = queries_during { again = READERS.index_with { |reader| held.public_send(reader) } }
      assert_empty repeated, "#{shape} queried again for what it already held"
      READERS.each { |reader| assert_same first[reader], again[reader], "#{shape} rebuilt #{reader}" }
    end
  end

  # --- hidden files --------------------------------------------------------------------------

  test "the folder shape leaves a dot-file out of its rows and its count unless hidden files are shown" do
    file("plain.stl")
    file(".secret.stl")

    hiding = listing
    assert_equal %w[plain.stl], names(hiding)
    assert_equal 1, hiding.child_count

    showing = listing(show_hidden: true)
    assert_equal %w[.secret.stl plain.stl], names(showing)
    assert_equal 2, showing.child_count
  end

  test "the flat shape leaves a dot-file out of its rows and its count unless hidden files are shown" do
    file("plain.stl")
    file(".secret.stl")

    hiding = listing(exts: %w[stl])
    assert_equal %w[plain.stl], names(hiding)
    assert_equal 1, hiding.match_count

    showing = listing(exts: %w[stl], show_hidden: true)
    assert_equal %w[.secret.stl plain.stl], names(showing)
    assert_equal 2, showing.match_count
  end

  private
    # The house stub helper (text_file_creation_test.rb carries the same body; Minitest 6 has no stub).
    def replacing(owner, name, replacement)
      mod = owner.singleton_class
      own = mod.instance_methods(false).include?(name)
      original = mod.instance_method(name)
      mod.define_method(name, &replacement)
      yield
    ensure
      own ? mod.define_method(name, original) : mod.remove_method(name)
    end

    # The port's real answer with one node's key missing: what a listing reads when a row is
    # tombstoned between its own query and the port's.
    def without_port_answer_for(node, &)
      port = FileLayer.current
      real = port.method(:stat_all)
      replacing(port, :stat_all, ->(user, node_ids:) { real.call(user, node_ids:).except(node.node_id) }, &)
    end

    # Swap one of the listing's bounds for a block: seeding 2001 files to reach FLAT_LIMIT would cost
    # more than the rest of this file. Safe because the suite parallelises by process and a worker
    # runs its tests serially (files_type_filter_test.rb carries the same body).
    def with_const(owner, name, value)
      original = owner.const_get(name)
      owner.send(:remove_const, name)
      owner.const_set(name, value)
      yield
    ensure
      owner.send(:remove_const, name)
      owner.const_set(name, original)
    end

    # The SQL a block issues, counted as page_query_budget_test.rb counts it. Not Rails'
    # assert_no_queries: that one skips an answer served from the query cache, which is on for the
    # length of a test, so a reader that ran its query again would be counted as silent.
    def queries_during
      seen = []
      sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |_, _, _, _, payload|
        unless payload[:name].in?([ "SCHEMA", "TRANSACTION" ]) || payload[:sql].start_with?("PRAGMA")
          seen << payload[:sql]
        end
      end
      yield
      seen
    ensure
      ActiveSupport::Notifications.unsubscribe(sub)
    end
end
