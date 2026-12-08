require "test_helper"

module Maker
  # What the Laser, CNC and Design places hold (Maker::FilePlaces). The extensions are DERIVED from
  # ROLE_BY_EXT, so the first test writes them out: a derived list compared with a second derivation
  # of itself could never fail, and the point is that a format moving role moves a place on purpose.
  class FilePlacesTest < ActiveSupport::TestCase
    test "each place holds the extensions of its roles" do
      held = FilePlaces::ALL.to_h { |place| [ place.key, place.exts.sort ] }
      assert_equal({ "laser" => %w[lbrn lbrn2],
                     "cnc" => %w[gco gcode mage nc ngc tap],
                     "design" => %w[ai dxf svg] }, held)
    end

    # THE PLACES AND THE PROJECT FOLDERS AGREE: a place shows across the library what a project's
    # folder of the same name holds inside one project. A role filed into a different seed folder
    # would split the two silently.
    test "every role a place names files into the project folder of the place's own name" do
      FilePlaces::ALL.each do |place|
        place.roles.each do |role|
          assert_equal place.key, Maker::ProjectFolders::ROLE_FOLDERS.fetch(role),
                       "the #{role} role is in the #{place.key} place but files into another folder"
        end
      end
      # And the other way: no role filed into one of those folders is missing from its place.
      FilePlaces::ALL.each do |place|
        filed = Maker::ProjectFolders::ROLE_FOLDERS.select { |_role, folder| folder == place.key }.keys
        assert_equal filed.sort, place.roles.sort, "the #{place.key} folder holds a role its place does not"
      end
    end

    test "no extension is in two places, and every one is one the type filter accepts" do
      exts = FilePlaces::ALL.flat_map(&:exts)
      assert_equal exts.uniq, exts
      exts.each { |ext| assert_match FilesController::EXT_RE, ext }
    end

    test "every place has a glyph of its own" do
      FilePlaces::ALL.each do |place|
        assert ShellHelper::ICON_PATHS.key?(place.key.to_sym), "the #{place.key} place has no rail icon"
      end
      glyphs = FilePlaces::ALL.map { |place| ShellHelper::ICON_PATHS[place.key.to_sym] }
      assert_equal glyphs.uniq, glyphs
    end

    test "find answers a place by its key and nil for anything else" do
      assert_equal "CNC", FilePlaces.find("cnc").label
      assert_nil FilePlaces.find("models")
      assert_nil FilePlaces.find(nil)
    end
  end
end
