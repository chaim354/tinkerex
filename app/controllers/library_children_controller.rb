class LibraryChildrenController < ApplicationController
  include AddonOrigins
  include LibraryDirLookup

  # GET /library/children?parent=<node_id>&files=0|1&menu=0|1 -> one folder's children as JSON:
  #   { parent: <id|null>, crumbs: [{node_id,name}…], entries: [{node_id,name,kind}…] }
  # A blank, foreign or stale `parent` resolves to the library root, never another user's tree.
  # Folders always; files only when files=1. `menu=1` adds each entry's right-click menu (#row_menus).
  #
  # `visible_entries` is the Files page's own display filter, so `.git`, dot-files and build output
  # are never offered as destinations the write guards would then refuse. A display filter only:
  # nothing is skipped at the scan, so no node becomes unpairable (§14b).
  def index
    parent  = resolve_dir(params[:parent])
    scope   = current_user.nodes.present.visible_entries.where(parent_node_id: parent&.node_id)
    scope   = scope.where(kind: "dir") unless params[:files] == "1"
    nodes   = scope.to_a.sort_by { |n| [ n.dir? ? 0 : 1, n.name.downcase ] }
    menus   = params[:menu] == "1" ? row_menus(nodes) : {}
    entries = nodes.map do |n|
      entry = { node_id: n.node_id, name: n.name, kind: n.kind }
      menus.key?(n.node_id) ? entry.merge(menu: menus[n.node_id]) : entry
    end
    render json: { parent: parent&.node_id, crumbs: crumbs(parent), entries: entries }
  end

  private

  # Each row's right-click menu, for the project page's browser view, which builds its rows in the
  # browser. The payload is the same FilesHelper hashes the server-rendered rows use, so
  # filemenu_controller.js never assembles a URL itself. Keys become attribute names, and nils are
  # dropped: a nil would arrive as an attribute holding "null", and a present attribute is an entry.
  #
  # One origin lookup for the listing, never one per row (library_browse_test.rb).
  def row_menus(nodes)
    origins = addon_origins_for(nodes.reject(&:dir?).map(&:node_id))
    nodes.to_h do |n|
      data = n.dir? ? helpers.folder_menu_data(n.node_id, n.name) : helpers.file_menu_data(n, origins[n.node_id])
      [ n.node_id, data.compact.transform_keys { |key| key.to_s.dasherize } ]
    end
  end

  # Root -> folder as [{node_id,name}], every hop scoped to current_user, with a cycle guard.
  def crumbs(folder)
    out = []
    seen = Set.new
    node = folder
    while node && seen.add?(node.node_id)
      out.unshift(node_id: node.node_id, name: node.name)
      node = node.parent_node_id &&
             current_user.nodes.present.find_by(node_id: node.parent_node_id, kind: "dir")
    end
    out
  end
end
