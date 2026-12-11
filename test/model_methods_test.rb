require "test_helper"

# Outside app/models, an operation is asked of the record (`node.move_to`, `project.attach`,
# `user.library_tree`), never of the nested object that implements it (`Node::Move.new(node).to`).
# The nested objects are free to change shape; the record's method is the contract. CLAUDE.md §14d.
class ModelMethodsTest < ActiveSupport::TestCase
  ROOT = Rails.root

  # Each implementation object, and the entry points that only app/models may call on it. Constants
  # and value classes on these objects (`Node::Move::Collision`) may be named from anywhere.
  IMPLEMENTATIONS = {
    "Node::Move" => %w[new valid_leaf_name?],
    "Node::TextSave" => %w[save],
    "Library::Tree" => %w[new],
    "Library::Folder" => %w[new ensure_path! create_child!],
    "Library::Listing" => %w[for],
    "Library::Reset" => %w[new],
    "Project::Attacher" => %w[new owners_by_node],
    "Project::Creation" => %w[save],
    "Project::Intake" => %w[for_user for_node for_project destination_for],
    "Project::Discovery" => %w[for_user adoptable_name?],
    "Project::Publication" => %w[new permitted_cover_ids],
    "Project::FolderListing" => %w[new],
    "Project::Groups" => %w[claims by_folder],
    "Project::AttachPicker" => %w[rows],
    "Project::LooseFilingNotes" => %w[for],
    "Project::HiddenRows" => %w[for],
    "Project::Hub" => %w[new],
    "Project::Models" => %w[for],
    "Project::LayoutDocument" => %w[new],
    "Release::Snapshot" => %w[new],
    "Release::Tags" => %w[for],
    "Bom::Csv" => %w[render],
    "Model::Intake" => %w[for_user],
    "Model::Intake::Prune" => %w[for_user],
    "Model::Folder" => %w[model_in],
    "Model::Projects" => %w[group],
    "Model::ProjectChoices" => %w[for],
    "Shelf::Catalog" => %w[ensure! count_for],
    "FilingRule::Lookup" => %w[for seed!],
    "FileAttachment::Reaper" => %w[reap_all! reap!],
    "AddonFile::Origin" => %w[for link_for]
  }.freeze

  CALLER_GLOBS = %w[
    app/controllers/**/*.rb app/helpers/**/*.rb app/jobs/**/*.rb app/mcp/**/*.rb
    app/mailers/**/*.rb app/views/**/*.erb lib/**/*.rb lib/**/*.rake
  ].freeze

  test "no caller outside app/models invokes an operation on a nested implementation object" do
    files = CALLER_GLOBS.flat_map { |glob| Dir[ROOT.join(glob)] }.sort
    assert_operator files.size, :>, 300, "the scan found too few files to mean anything"

    offenders = files.flat_map do |file|
      code_lines(file).each_with_index.filter_map do |line, index|
        next unless (call = forbidden_call(line))

        "#{Pathname.new(file).relative_path_from(ROOT)}:#{index + 1}  #{call}"
      end
    end

    assert_empty offenders, <<~MSG
      These call an operation on a nested object from outside app/models. Ask the record instead
      (see the object's model for its method), or add the method there:
        #{offenders.join("\n  ")}
    MSG
  end

  # The list above cannot rot quietly: a renamed object or entry point fails here.
  test "every listed implementation object and entry point exists" do
    missing = IMPLEMENTATIONS.flat_map do |name, entry_points|
      object = name.safe_constantize
      next [ "#{name} (no such constant)" ] unless object

      entry_points.reject { |entry_point| object.respond_to?(entry_point) }.map { |entry_point| "#{name}.#{entry_point}" }
    end

    assert_empty missing, "listed in ModelMethodsTest::IMPLEMENTATIONS but not in the code: #{missing.join(', ')}"
  end

  private
    # The file's lines with comments blanked, so line numbers still match. An ERB comment can span
    # lines, so it is removed from the whole text first.
    def code_lines(file)
      source = File.read(file)
      source = source.gsub(/<%#.*?%>/m) { |comment| "\n" * comment.count("\n") } if file.end_with?(".erb")
      source.lines(chomp: true).map { |line| line.lstrip.start_with?("#") ? "" : line }
    end

    def forbidden_call(line)
      IMPLEMENTATIONS.each do |name, entry_points|
        entry_points.each do |entry_point|
          pattern = /(?<![A-Za-z0-9_])(?:::)?#{Regexp.escape(name)}\.#{Regexp.escape(entry_point)}(?![A-Za-z0-9_?!])/
          return "#{name}.#{entry_point}" if line.match?(pattern)
        end
      end
      nil
    end
end
