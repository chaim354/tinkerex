# The folder lookup shared by the folder/file chooser's two JSON doors (one folder's children, New
# Folder). Session-authed web UI, not the device-token API. Reads the `nodes` catalog, which every
# backend populates, and creates folders only through Library::Folder. No bytes flow through here
# (§15).
module LibraryDirLookup
  extend ActiveSupport::Concern

  private

  def resolve_dir(id)
    id.present? ? current_user.nodes.present.find_by(node_id: id, kind: "dir") : nil
  end
end
