module Projects
  # POST /bom_lines/:id/consume — consume a stock line's quantity for the project (stage 2, S2-4).
  # Consume is the ledger's one door, Maker::InventoryTransaction.apply!, posted with the project
  # so the transaction records what it was for. Split out of Projects::BomLinesController, whose
  # header describes the BOM's other doors; the flash and ledger wording is Projects::BomLineNotices.
  class BomLineConsumptionsController < ApplicationController
    include BomLineNotices

    def create
      line = current_user.maker_bom_lines.includes(:inventory_item, bom: :project).find(params[:id])
      project = line.bom.project
      item = line.target_kind == :inventory_item ? line.inventory_item : nil
      return back_to(project, alert: "Only a stock line can be consumed.") unless item

      Maker::InventoryTransaction.apply!(item:, user: current_user, delta: -line.quantity, reason: "consumed",
                                         project_id: project.id, note: "BOM: #{line_label(line)}")
      back_to(project, notice: "Consumed #{fmt_qty(line.quantity)} #{item.unit} of #{item.name} for #{project.name}.")
    # The ledger decides what it will post. A line's quantity passes BomLine's greater_than: 0 and can
    # still be one the ledger refuses (Infinity does), so the refusal comes back here as the alert.
    rescue ActiveRecord::RecordInvalid => e
      back_to(project, alert: "Nothing was consumed: #{e.record.errors.full_messages.to_sentence}.")
    end
  end
end
