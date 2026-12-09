module V1
  module Maker
    module Boms
      class RollupsController < V1::BaseController
        include V1::Maker::BomJson

        # GET /v1/maker/boms/:id/rollup — every line with its resolved target.
        def show
          bom = current_user.maker_boms.find(params[:id])
          render json: {
            bom: bom_json(bom),
            lines: bom.lines.map { |line| rollup_line_json(line) }
          }
        end

        private

        def rollup_line_json(line)
          { id: line.id, reference: line.reference, quantity: line.quantity, unit: line.unit,
            notes: line.notes, position: line.position,
            target_kind: line.target_kind, target: line.resolved_target }
        end
      end
    end
  end
end
