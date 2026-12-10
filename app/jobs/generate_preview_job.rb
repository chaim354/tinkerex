# Orchestrates one preview: start (pending → processing; a `rebuilding` row keeps its picture) →
# fetch bytes → pick a renderer → attach → ready.
#
# Terminal states:
#   ready       — rendered + asset attached.
#   unsupported — no permissive renderer for this file type (e.g. .sldprt), the renderer's
#                 toolchain isn't installed, or the file is over MAX_PREVIEW_BYTES. Not an
#                 error: the job does not raise, so nothing retries.
#   failed      — a real error while fetching bytes or rendering.
#
# The renderer comes from Previews::Registry; adding a format changes the registry, never
# this orchestrator.
class GeneratePreviewJob < ApplicationJob
  queue_as :default

  Unsupported = Class.new(StandardError)

  # The argument is a primary-database row id, but the job lives in the queue database, so
  # without this `perform_later` commits before the caller's transaction does. A worker can then
  # run first, find no row, and `discard_on ActiveRecord::RecordNotFound` swallows the job
  # silently, leaving the preview `pending` forever. Previews::Enqueue is called inside a
  # transaction by every addon save. Set per job because it belongs beside that `discard_on`;
  # with no transaction open the enqueue happens immediately.
  self.enqueue_after_transaction_commit = true

  # The largest file worth a preview, which is not the largest file allowed (FileLayer::MAX_BYTES
  # caps uploads). Rendering buffers the whole file in the worker, which shares the web process,
  # and on S3 every render is a full billed download; a bigger mesh does not make a better
  # thumbnail. Operator-tunable: raise it on a fast local share, lower it on metered storage.
  #
  # Over the ceiling resolves to `unsupported`, not `failed`: nothing failed, and `failed` would
  # invite a retry that re-reads the same bytes.
  MAX_PREVIEW_BYTES = ENV.fetch("PREVIEW_MAX_BYTES", 32.megabytes).to_i

  # A preview can be destroyed (e.g. file deleted) before this enqueued job runs.
  discard_on ActiveRecord::RecordNotFound

  # A transient byte-store failure (creds blip, 5xx, network) is retried rather than marked
  # terminal. Once attempts run out the preview stays in flight (`processing`, or `rebuilding`
  # with its old picture up), so the STALLED_AFTER re-enqueue can still heal it.
  retry_on Node::Bytes::FetchError, wait: :polynomially_longer, attempts: 5

  def perform(preview_id, filename: nil)
    # find outside the begin/rescue so a missing record reaches discard_on.
    preview = Preview.find(preview_id)

    # What this run is rendering, captured before any work. A preview row is one per (node, kind)
    # and is repointed as content or renderer revision moves, so a slow render of old content
    # must not land on a row that now claims newer content (§14b). Both coordinates are compared.
    target = [ preview.version_id, preview.renderer_revision ]

    begin
      # The start is compare-and-set like every other write here: a row that moved on is answered
      # by the job enqueued for it, so this one stops.
      #
      # It moves `pending` and nothing else. `rebuilding` in particular must keep its old picture
      # up through the render; writing `processing` over it shows a spinner instead.
      started = commit_if_current(preview, target) do
        preview.update!(status: "processing", error: nil) if preview.status == "pending"
      end
      return unless started

      # An explicit filename wins. Otherwise the name comes from the node row: preview.node_id is
      # a UUID with no extension, so renderer selection would land on "unsupported". The row is
      # always read, because its `size` is what the ceiling below judges.
      node = preview.user.nodes.find_by(node_id: preview.node_id)
      name = filename.presence || node&.name || preview.node_id
      renderer = Previews::Registry.for_filename(name)

      ext = File.extname(name.to_s).downcase.delete_prefix(".")
      raise Unsupported, "no preview renderer for .#{ext}" if renderer.nil?
      raise Unsupported, "renderer toolchain unavailable for .#{ext}" unless Previews::Registry.available_for?(renderer, preview.kind)
      refuse_if_oversized!(node, ext)

      bytes  = preview.user.read_library_bytes(node_id: preview.node_id, version_id: preview.version_id)
      result = Previews::Registry.render(renderer, bytes, ext:, kind: preview.kind)

      commit_if_current(preview, target) do
        preview.asset.attach(
          io: StringIO.new(result[:bytes]),
          filename: "#{preview.kind}-#{preview.id}#{asset_ext(result[:content_type])}",
          content_type: result[:content_type]
        )
        preview.update!(status: "ready", width: result[:width], height: result[:height],
                        metadata: result[:metadata], error: nil)
      end
    rescue Unsupported => e
      # A deliberate terminal state; not re-raised, so nothing retries.
      commit_if_current(preview, target) { preview.update!(status: "unsupported", error: e.message) }
    rescue Node::Bytes::FetchError => e
      # Transient: leave the in-flight status alone and re-raise so retry_on retries.
      commit_if_current(preview, target) { preview.update!(error: "#{e.class}: #{e.message} (retrying)") }
      raise
    rescue StandardError => e
      commit_if_current(preview, target) { preview.update!(status: "failed", error: "#{e.class}: #{e.message}") }
    end
  end

  private

  # Decline a file too big to be worth rendering (MAX_PREVIEW_BYTES).
  #
  # Judged on the catalog row, where the size is free on every backend; asking the port would
  # cost a HEAD per object on S3.
  #
  # An unknown size proceeds: refusing on "I don't know" would stop previewing files whose row is
  # merely incomplete. FileLayer::MAX_BYTES still bounds the read on every adapter, as the shared
  # adapter contract requires.
  def refuse_if_oversized!(node, ext)
    size = node&.size
    return if size.nil? || size <= MAX_PREVIEW_BYTES

    raise Unsupported,
          "#{ext.presence || 'file'} is #{ActiveSupport::NumberHelper.number_to_human_size(size)}, " \
          "over the #{ActiveSupport::NumberHelper.number_to_human_size(MAX_PREVIEW_BYTES)} preview " \
          "ceiling (raise PREVIEW_MAX_BYTES to render larger files)"
  end

  # Write ONLY if the row still points at the content this run rendered, and the maker has not
  # chosen its picture in the viewer since (`Preview#viewer?`); true when it did.
  #
  # Every write goes through here, the start and every terminal one, not just success: a stale
  # `unsupported` or `failed` is as wrong as a stale image, and `failed` would overwrite the newer
  # content's verdict.
  #
  # Losing the write is the correct outcome: whoever repointed the row also enqueued a job for the
  # new content.
  def commit_if_current(preview, target)
    preview.reload
    # Never over a picture the maker chose in the viewer ("Use this view as preview").
    return false if preview.viewer?
    return false if [ preview.version_id, preview.renderer_revision ] != target

    yield
    true
  rescue ActiveRecord::RecordNotFound
    false # the row was deleted mid-render; nothing to write and nothing wrong
  end

  def asset_ext(content_type)
    case content_type
    when "image/svg+xml"     then ".svg"
    when "image/png"         then ".png"
    when "image/jpeg"        then ".jpg"
    when "model/gltf-binary" then ".glb"
    when "application/json"  then ".json"
    else ".bin"
    end
  end
end
