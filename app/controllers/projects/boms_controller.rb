module Projects
  # The bill of materials' full page: every line, where the project page's panel shows only
  # Project::Hub::BOM_PANEL_CAP. Read-only. A GET never creates a BOM; Project#current_bom answers nil for a project
  # with none, and the view renders the empty state and the composer, as the panel does.
  class BomsController < ApplicationController
    # The page's own live-node index for file line targets (PageNodes).
    include PageNodes

    def show
      @project = current_user.projects.find_by!(slug: params[:project_id])
      @bom = @project.current_bom
      @lines = @bom ? @bom.lines.includes(:inventory_item, :supplier).to_a : []
      @line_nodes = live_nodes_for(@lines.filter_map(&:node_id))
      @rollup = Bom::Rollup.new(@lines)
      @items = current_user.inventory_items.order(:name).pluck(:name, :id)
      @suppliers = current_user.suppliers.order(:name).pluck(:name, :id)
    end
  end
end
