module V1
  module Maker
    # A BOM's JSON, shared by V1::Maker::BomsController and Boms::RollupsController (the rollup
    # answers the same short shape, then its lines).
    module BomJson
      private

      def bom_json(bom, full: false)
        base = { id: bom.id, project_id: bom.project_id, name: bom.name, revision: bom.revision,
                 created_at: bom.created_at, updated_at: bom.updated_at }
        return base unless full
        base.merge(line_count: bom.lines.count)
      end
    end
  end
end
