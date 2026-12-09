module Projects
  # Two of the bill of materials' three write doors; consume is Projects::BomLineConsumptionsController.
  # One BOM per project on the web, the latest revision (Project#current_bom), created by the first
  # line's POST and never by a reader.
  #
  # Plain forms and redirects, no turbo_stream: lines change rarely, so the no-JS path is the path.
  # A refused line answers 422 with the composer open and every field as posted, through the
  # Projects::ComposerRefusal concern.
  class BomLinesController < ApplicationController
    include Projects::ComposerRefusal
    include BomLineNotices

    # The project panel's row cap, shared with the panel view rather than repeated as a literal.
    PANEL_CAP = 8
    TARGETS = %w[stock file text].freeze

    def create
      project = current_user.projects.find_by!(slug: params[:project_id])
      # `posted` is what the maker typed, kept whole for a refusal; `attrs` drops the unchosen targets.
      posted = line_params.to_h.symbolize_keys
      attrs = posted.dup
      kind = params.dig(:bom_line, :target_kind).to_s
      unless TARGETS.include?(kind)
        return refuse(project, posted, kind, "Pick what the line points at: stock, a file, or a part name.")
      end
      # Exactly one target, chosen by the radio. The other inputs are dropped so a filled-in but
      # unchosen field cannot make the model's exactly_one_target refuse the line.
      attrs[:inventory_item_id] = nil unless kind == "stock"
      attrs[:node_id] = nil unless kind == "file"
      attrs[:part_name] = nil unless kind == "text"
      case kind
      when "stock"
        # A stock line is counted in its item's unit, which BomLine#unit reads from the item, so
        # nothing is copied here. A foreign item is the model's to refuse.
        return refuse(project, posted, kind, "Pick a stock item.") if attrs[:inventory_item_id].blank?
      when "file"
        # Scoped to this user's live nodes, so a crafted node_id cannot point at another tenant's
        # file (CLAUDE.md §8).
        node = current_user.nodes.present.find_by(node_id: attrs[:node_id], kind: "file")
        return refuse(project, posted, kind, "That file isn't in your library. Choose another.") unless node
      when "text"
        return refuse(project, posted, kind, "Enter a part name.") if attrs[:part_name].blank?
      end

      # The BOM and its first line land together or not at all, so a line the model refuses never
      # leaves an empty BOM behind.
      line = nil
      Bom.transaction do
        bom = project.current_bom || project.boms.create!(user: current_user)
        line = bom.lines.new(attrs.merge(user: current_user, position: (bom.lines.maximum(:position) || -1) + 1))
        raise ActiveRecord::Rollback unless line.save
      end
      if line.persisted?
        back_to(project, notice: "Added #{line_label(line)}.")
      else
        refuse(project, posted, kind, "Not added: #{line.errors.full_messages.to_sentence}.")
      end
    end

    def destroy
      line = current_user.bom_lines.find(params[:id])
      project = line.bom.project
      label = line_label(line)
      line.destroy!
      back_to(project, notice: "Removed #{label}.")
    end

    private

    # The composer again, open, holding the unsaved draft line, the chosen radio and the chosen
    # file's name for the chooser's label.
    def refuse(project, posted, kind, error)
      file_name = posted[:node_id].presence && current_user.nodes.present.find_by(node_id: posted[:node_id])&.name
      refuse_in_composer(project, id: "bom-composer", partial: "projects/bom_composer",
                         locals: { project:, draft: BomLine.new(posted), kind:, file_name:, error:,
                                   items: current_user.inventory_items.order(:name).pluck(:name, :id),
                                   suppliers: current_user.suppliers.order(:name).pluck(:name, :id) },
                         title: "Add a line to the bill of materials")
    end

    def line_params
      params.require(:bom_line).permit(
        :reference, :quantity, :unit, :inventory_item_id, :node_id, :part_name, :supplier_id, :notes
      )
    end
  end
end
