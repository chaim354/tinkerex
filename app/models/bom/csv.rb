require "csv"

# The public bill of materials as CSV: five columns and nothing else.
#
# It repeats the privacy rule of `public/projects/_bom.html.erb`: a design-file line whose node
# the project does not permit is written as the line's own free text, never as the node's name,
# because a BOM line may point anywhere in the owner's library and naming it would publish a
# private filename. `pub.permits?` is the same object the page and the file route ask, so the
# three cannot disagree.
#
# No stock, supplier or notes: on-hand counts and suppliers are private. The column list is a
# frozen constant and the test asserts the header exactly, so none is added back.
#
# An empty BOM is a header-only file, not an empty one: zero bytes reads as "something went wrong".
class Bom::Csv
  HEADERS = %w[reference part quantity unit file].freeze

  def self.render(lines, pub) = new(lines, pub).render

  def initialize(lines, pub)
    @lines = lines
    @pub = pub
  end

  def render
    CSV.generate do |csv|
      csv << HEADERS
      @lines.each { |line| csv << row_for(line) }
    end
  end

  private

  def row_for(line)
    node = permitted_node(line)
    # `file` names the path inside the bundle, so a row points at a file beside it in the same zip.
    # A permitted file the bundle does not hold (from elsewhere, or past FILE_CAP) gets its name.
    file = node && (@pub.bundle_path_for(node.node_id) || node.name)
    [ defuse(line.reference), defuse(part_for(line, node)), line.quantity, defuse(line.unit), defuse(file) ]
  end

  # A stranger opens this file in a spreadsheet, where a cell beginning `=`, `+`, `-`, `@`, a tab
  # or a carriage return is a formula that would run in the visitor's sheet. A leading apostrophe
  # makes it text again. Only this export needs it: `Sheet#to_csv` preserves formulas on purpose,
  # because that is the owner downloading their own sheet.
  FORMULA_LEAD = /\A[=+\-@\t\r]/

  def defuse(value)
    return value unless value.is_a?(String) && value.match?(FORMULA_LEAD)

    "'#{value}"
  end

  # The node this line points at, only when the project permits it. Resolved through the same
  # live-node index (`page_nodes`) the partial uses.
  def permitted_node(line)
    return nil unless line.target_kind == :design_file

    node = @pub.page_nodes[line.node_id]
    node && @pub.permits?(node) ? node : nil
  end

  def part_for(line, node)
    case line.target_kind
    when :inventory_item then line.inventory_item&.name || line.part_name
    when :design_file    then node&.name || line.part_name
    when :free_text      then line.part_name
    end
  end
end
