require "open3"
require "tempfile"

module Previews
  # STL -> thumbnail PNG via the in-repo `stl-thumbnailer` binary (tools/stl-thumbnailer): a
  # pure-CPU software rasterizer (euc, Apache/MIT), with no GPU, OpenGL/Mesa or headless browser.
  # The same crate runs in the desktop client, so a device holding the file can render the
  # thumbnail; this server path is the fallback (e.g. web uploads).
  #
  # A box without the binary (STL_THUMBNAILER_BIN) marks the preview `unsupported`, and tests skip.
  module Stl
    module_function

    RenderError = Class.new(StandardError)

    EXTENSIONS = %w[stl].freeze

    BIN = ENV.fetch("STL_THUMBNAILER_BIN", "stl-thumbnailer").freeze

    # Which build of the renderer produced a stored thumbnail (§14h). A finished design's content
    # never changes, so without a bump every STL in a library serves the old picture forever.
    #
    #   1 -> the original Y-up camera
    #   2 -> Z-up (tools/stl-thumbnailer's `auto_frame`)
    #   3 -> ink on paper: a white ground and the palette's material (`Previews::Palette`).
    #        `ThreeMf::THUMBNAIL_REVISION` moves with this: its mesh fallback renders through here.
    #
    # Declared here, not only in the crate, because Rails is what must invalidate a cached row.
    # Rebuilding the binary without bumping this leaves the library's pictures unchanged.
    THUMBNAIL_REVISION = 3

    # One number: this renderer produces no `geometry` payload. The signature matches the
    # measurable renderers' so `Enqueue.revision_for` has one way to ask.
    def payload_revision(_kind) = THUMBNAIL_REVISION

    def available?
      # Running the binary (even with no/invalid args → usage + non-zero exit) confirms it
      # exists; only a missing/inexecutable binary raises ENOENT/EACCES.
      Open3.capture2e(BIN)
      true
    rescue Errno::ENOENT, Errno::EACCES
      false
    end

    # PNG thumbnail. `kind` is ignored: the interactive 3D path is client-side. Returns
    # { bytes:, content_type:, width:, height: }.
    def render(stl_bytes, size: 512, kind: "thumbnail", ext: nil) # rubocop:disable Lint/UnusedMethodArgument
      Tempfile.create([ "stl-in", ".stl" ]) do |fin|
        fin.binmode
        fin.write(stl_bytes.b)
        fin.flush

        out_path = "#{fin.path}.png"
        begin
          _stdout, stderr, status = Open3.capture3(BIN, fin.path, out_path, size.to_s, size.to_s)
          unless status.success? && File.exist?(out_path) && File.size?(out_path)
            raise RenderError, "stl-thumbnailer failed (#{status.exitstatus}): #{stderr.to_s[0, 300]}"
          end

          { bytes: File.binread(out_path), content_type: "image/png", width: size, height: size }
        ensure
          File.delete(out_path) if File.exist?(out_path)
        end
      end
    rescue Errno::ENOENT => e
      raise RenderError, "stl-thumbnailer not runnable: #{e.message}"
    end
  end
end
