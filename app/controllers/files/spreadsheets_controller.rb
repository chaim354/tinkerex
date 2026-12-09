module Files
  # The workbook viewer's two doors, JSON both ways for spreadsheet_controller.js: GET hands the grid
  # its payload, PATCH writes a list of edits back to the same library file.
  #
  # The save is the shared in-place save (`save_library_file`, Node::TextSave), never a copy of it:
  # the stale check against catalog and store, `replace: true` so the node survives, the pending git
  # edit and the preview re-enqueue all live there, on every backend (§14a, git-editing.md). This door
  # adds only the workbook parts: reading, applying the operations (Xlsx::Edit) and the bounds.
  #
  # The token is checked here before the read and again at the write. Operations made against one
  # version would edit cells the maker never saw in another; the early check saves a read, the save's
  # check closes the window after it. On share and s3 the catalog answers from the last scan, so the
  # store arm is what catches a desktop edit.
  #
  # Bytes pass through Rails, as in every server-side rewrite (§15's stated departures), bounded by
  # Package::MAX_BYTES on the catalog's size before any byte moves.
  class SpreadsheetsController < ApplicationController
    # A save is a list of small operations; the cap stops a body that is something else from being
    # parsed at all.
    MAX_BODY = 8 * 1024 * 1024

    def show
      node = workbook_node or return
      info = FileLayer.current.stat(current_user, node_id: node.node_id)
      return refuse(:unprocessable_entity, too_large) if info.size.to_i > Xlsx::Package::MAX_BYTES

      bytes = FileLayer.current.read(current_user, node_id: node.node_id)
      workbook = Xlsx::Workbook.new(Xlsx::Package.open(bytes))
      render json: workbook.payload.merge(content_token: info.content_token,
                                          row_cap: Xlsx::Workbook::ROW_CAP,
                                          col_cap: Xlsx::Workbook::COL_CAP)
    rescue Xlsx::Unreadable => e
      refuse(:unprocessable_entity, e.message)
    rescue FileLayer::FetchError
      refuse(:service_unavailable, ::FilesController::UNREACHABLE)
    rescue FileLayer::NotFound
      refuse(:not_found, Node::TextSave::REMOVED)
    end

    def update
      node = workbook_node or return
      if request.content_length.to_i > MAX_BODY
        return refuse(:payload_too_large, "Too many changes to save at once. Save more often.")
      end

      base_token = params[:base_token].to_s
      info = FileLayer.current.stat(current_user, node_id: node.node_id)
      return refuse(:conflict, Node::TextSave::STALE) if info.content_token.to_s != base_token
      return refuse(:unprocessable_entity, too_large) if info.size.to_i > Xlsx::Package::MAX_BYTES

      bytes = Xlsx::Edit.apply(FileLayer.current.read(current_user, node_id: node.node_id), params[:ops])
      root = Library::WorkingTree.new(current_user).root_for(node)
      result = current_user.save_library_file(node:, parent_node_id: node.parent_node_id,
                                              name: node.name, body: bytes, base_token:, repo_root_node_id: root&.node_id)
      return refuse(result.status, result.error) unless result.ok

      render json: { ok: true, content_token: result.content_token }
    rescue Xlsx::Refused, Xlsx::Unreadable => e
      refuse(:unprocessable_entity, e.message)
    rescue FileLayer::FetchError
      refuse(:service_unavailable, ::FilesController::UNREACHABLE)
    rescue FileLayer::NotFound
      refuse(:conflict, Node::TextSave::REMOVED)
    end

    private

    # The maker's own live file, and a workbook by the same vocabulary the file page asks, so the two
    # cannot disagree about which files have this door.
    def workbook_node
      node = current_user.nodes.present.find_by(node_id: params[:file_id], kind: "file")
      return node if node && FilePreview::SPREADSHEET_EXTS.include?(File.extname(node.name).downcase.delete("."))

      refuse(:not_found, "That workbook is not in your library.")
      nil
    end

    def too_large = "This workbook is too large to open here. Download it to open it in Excel or LibreOffice."

    def refuse(status, message) = render(json: { ok: false, error: message }, status:)
  end
end
