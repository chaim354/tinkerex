module Projects
  # How a BOM line's doors answer: back to the page the button was on, with a flash naming the line.
  # Shared so a line reads the same in every flash and in the ledger note a consumption writes.
  module BomLineNotices
    private

    def back_to(project, **flash_args) = redirect_back_or_to(project_path(project), **flash_args)

    # The name a flash or ledger note uses for a line: the reference if the user gave one, else the
    # target's name with the quantity folded in ("NEMA17 ×2"), so a note says how much this
    # consumption was for.
    def line_label(line)
      return line.reference if line.reference.present?
      target = case line.target_kind
      when :inventory_item then line.inventory_item&.name || "item"
      when :design_file then (current_user.nodes.present.find_by(node_id: line.node_id)&.name || "file")
      when :free_text then line.part_name
      else "line"
      end
      "#{target} ×#{fmt_qty(line.quantity)}"
    end

    # "2" for a whole quantity, "1.5" for a fractional one, the same rule the views use.
    # ActiveSupport::NumberHelper needs no view context.
    def fmt_qty(qty)
      ActiveSupport::NumberHelper.number_to_rounded(qty, precision: 3, strip_insignificant_zeros: true)
    end
  end
end
