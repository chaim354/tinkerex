# The port's Delivery consumed in one place, for Files::BlobsController#show and
# Public::FilesController#show. Three mechanisms, never a constructed path (CLAUDE.md §14a).
#
# The controller owns the disposition policy and it must not vary by backend: the same button gives
# the same answer on share, s3 and chunk_remote. How the bytes travel is FileLayer#download's answer.
# A concern rather than a superclass because the two callers descend from different bases on
# purpose (§14d), and a second copy of the policy would be the divergence §14a forbids.
module FileDelivery
  extend ActiveSupport::Concern

  # Content types safe to render inline in the app origin: raster images and the two video
  # containers the file page plays (Marcel answers `video/mp4` for `.m4v` too). The browser decodes
  # these as media, never as page script. Never add image/svg+xml (SVG can carry <script>) or
  # text/html: either would be stored XSS.
  SAFE_INLINE_TYPES = %w[
    image/png image/jpeg image/gif image/webp image/bmp
    image/x-icon image/vnd.microsoft.icon
    video/mp4 video/webm
  ].freeze

  private

  # `user` is the node's owner, which on the public side is not the requester. The port is always
  # asked in the owner's name, because a visitor has no library to resolve a node_id against.
  def deliver_file(user, node, download:)
    filename = node.name
    content_type = Marcel::MimeType.for(name: filename)
    # Inline only for SAFE_INLINE_TYPES and PDF; everything else is forced to a download, and
    # `?download=1` always attaches. PDF is safe because the browser's PDF viewer sandboxes any
    # embedded script; it never runs as page script in the app origin.
    inline_ok = !download && (SAFE_INLINE_TYPES.include?(content_type) || content_type == "application/pdf")
    disposition = inline_ok ? "inline" : "attachment"

    delivery = FileLayer.current.download(user, node_id: node.node_id, disposition:, content_type:)

    # No `else` on purpose: a new Delivery variant with no consumer must raise
    # NoMatchingPatternError, not serve a blank 200.
    case delivery
    in FileLayer::Delivery::Redirect(url:)
      # No disposition, type or nosniff headers here: the browser drops them from a 302. The policy
      # is signed into the URL instead (FileLayer::S3#download).
      redirect_to url, allow_other_host: true
    in FileLayer::Delivery::SendFile(path:)
      # `path` is consumed, never built or re-validated: Share#absolute_path's escape guard already
      # resolved it. A second check here would bypass that guard or drift from it.
      response.headers["X-Content-Type-Options"] = "nosniff"
      response.headers["Accept-Ranges"] = "bytes"
      return if File.file?(path) &&
                answer_range(File.size(path), disposition:, content_type:, filename:) { |r| FileSlice.new(path:, range: r) }

      send_file path, disposition:, type: content_type, filename:
    in FileLayer::Delivery::Stream(enum:, size:, slice:)
      response.headers["X-Content-Type-Options"] = "nosniff"
      if size && slice
        response.headers["Accept-Ranges"] = "bytes"
        return if answer_range(size, disposition:, content_type:, filename:) { |r| slice.call(r) }
      end

      response.headers["Content-Type"] = content_type
      response.headers["Content-Disposition"] =
        ActionDispatch::Http::ContentDisposition.format(disposition:, filename:)
      self.response_body = enum
    end
  end

  # HTTP Range on the two arms where Rails serves the bytes; a `<video>` needs it to play and seek
  # (Safari will not play at all if `bytes=0-1` gets a 200). The Redirect arm needs nothing, as the
  # store answers ranges. One rule for both arms, so share and chunk_remote answer alike:
  #
  #   - one satisfiable range -> 206 with Content-Range and exactly those bytes;
  #   - a range wholly past the end -> 416 with `bytes */size`;
  #   - anything else -> false, and the caller serves the whole file with a 200, which RFC 9110
  #     allows: no header, a malformed one, several ranges, an empty file, or an If-Range (this app
  #     sends no validator, so it is read as "the representation changed").
  #
  # A range of an attachment is still an attachment: same disposition and nosniff as the whole file.
  def answer_range(size, disposition:, content_type:, filename:)
    header = request.headers["Range"]
    return false if header.blank? || request.headers["If-Range"].present?

    ranges = Rack::Utils.get_byte_ranges(header, size)
    return false if ranges.nil? || ranges.size > 1

    if ranges.empty?
      response.headers["Content-Range"] = "bytes */#{size}"
      head :range_not_satisfiable
    else
      range = ranges.first
      response.headers["Content-Type"] = content_type
      response.headers["Content-Disposition"] =
        ActionDispatch::Http::ContentDisposition.format(disposition:, filename:)
      response.headers["Content-Range"] = "bytes #{range.begin}-#{range.end}/#{size}"
      response.headers["Content-Length"] = range.size.to_s
      self.status = :partial_content
      self.response_body = yield(range)
    end
    true
  end

  # A byte range of a file on disk, read in slices as the response is written, never whole into
  # memory. It has no `to_path` on purpose: Rack::Sendfile would hand a proxy the path, and the proxy
  # would send the whole file under our 206. The whole file keeps send_file and its acceleration.
  FileSlice = Data.define(:path, :range) do
    def each
      File.open(path, "rb") do |file|
        file.seek(range.begin)
        left = range.size
        while left.positive? && (chunk = file.read([ left, 64.kilobytes ].min))
          left -= chunk.bytesize
          yield chunk
        end
      end
    end
  end
end
