# The viewer one file gets on a maker's page. The file page and the model page's pane both ask
# `viewer_state_for` and render files/_viewer from it, so they cannot disagree.
#
# Maker-only, which is why it is not FilePreview: this reads `current_user`, and FilePreview is
# also included by a visitor's page that never reads the session (§14d). FilePreview#viewer_for
# stays the one answer to the kind.
module FileViewer
  extend ActiveSupport::Concern
  include FilePreview

  # Everything files/_viewer reads. `info` is the port's stat; `kind`, `gerber_layers` and
  # `gerber_single` are viewer_for's three facts; `manifest` is nil for anything not a 3MF.
  Viewer = Data.define(:node, :info, :kind, :gerber_layers, :gerber_single, :thumbnail, :manifest)

  private

  def viewer_state_for(node)
    info = FileLayer.current.stat(current_user, node_id: node.node_id)
    # Only the URL is this page's. The lambda never answers nil here: every live node of
    # current_user has a private byte route.
    kind, layers, single =
      viewer_for(user: current_user, node:, url: ->(n) { named_blob_file_path(n.node_id, filename: n.name) })
    token = info&.content_token
    Viewer.new(node:, info:, kind:, gerber_layers: layers, gerber_single: single,
               thumbnail: token && current_thumbnail(node, token),
               # The per-object colours and declared unit three.js's 3MFLoader ignores. Refuses by
               # name for a non-3MF, so it is safe for any file; on a 3MF it is one bounded port read,
               # cached by content token.
               manifest: ThreeMfManifest.for(user: current_user, node:))
  end

  # The thumbnail for this content and this build of its renderer, enqueueing when there is none.
  # The page must enqueue, not only read, or a bumped renderer revision never reaches a file whose
  # page is opened directly.
  #
  # A current row is asked `Enqueue.needs_job?` first: a lost job is healed here, and a `failed` one
  # never is (`retry_failed: false`), because these pages are opened again and again
  # (files-preview.md).
  #
  # Enqueue returns the repointed row (`pending` after a content change, so no older picture is shown
  # as current; `rebuilding` after a renderer bump, which keeps its picture) or nil when nothing can
  # render this name.
  def current_thumbnail(node, token)
    row = Previews::Enqueue.current_preview(user: current_user, node_id: node.node_id,
                                                   name: node.name, version_id: token,
                                                   kind: "thumbnail")
    revision = row && Previews::Enqueue.revision_for_name(node.name, row.kind)
    return row if row && !Previews::Enqueue.needs_job?(row, version_id: token, revision:,
                                                              retry_failed: false)

    Previews::Enqueue.call(user: current_user, node_id: node.node_id,
                                  name: node.name, version_id: token, kind: "thumbnail")
  end
end
