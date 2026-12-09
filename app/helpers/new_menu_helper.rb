# The top bar's New ▾ menu. What it creates lands in the validated folder the page renders
# (FolderDestination), so New creates exactly where Upload saves; nil, on a page with no folder,
# means the library root.
module NewMenuHelper
  def new_menu_folder_node_id = folder_destination&.node_id

  # The tool entries are not here: Tools::NewMenusController serves them to a lazy frame, so no page
  # render reads the addon registry (docs/invariants/addons.md).
end
