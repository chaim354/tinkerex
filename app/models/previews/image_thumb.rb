require "open3"
require "tempfile"

module Previews
  # Raster image -> a downscaled PNG grid thumbnail via the `vipsthumbnail` binary. The grid wants
  # one uniform, size-bounded raster rather than full-res photos. heic/heif/tif/tiff are not inline
  # anywhere (no target browser renders them), so this thumbnail is the only picture of them
  # (FileAttachment::INLINE_IMAGE_EXTS is the split).
  #
  # A subprocess on purpose, not the ruby-vips binding: in-process libvips starts a thread pool,
  # and the parallel test runner forks workers, which deadlocks (VIPS_CONCURRENCY=1 does not fix
  # it). CLAUDE.md §14e.
  #
  # A box without the binary (VIPSTHUMBNAIL_BIN) degrades these to `unsupported`.
  module ImageThumb
    module_function

    RenderError = Class.new(StandardError)

    # heic/heif decode through libheif and tif/tiff through libtiff, both in the shipped image;
    # image_thumb_test.rb's fixtures prove the decoders are wired.
    EXTENSIONS = %w[png jpg jpeg gif webp bmp heic heif tif tiff].freeze

    BIN = ENV.fetch("VIPSTHUMBNAIL_BIN", "vipsthumbnail").freeze

    def available?
      Open3.capture2e(BIN, "--vips-version")
      true
    rescue Errno::ENOENT, Errno::EACCES
      false
    end

    # A size×size-bounded PNG (aspect preserved). `ext` picks the input suffix so vipsthumbnail
    # loads the right decoder. Returns { bytes:, content_type:, width:, height: }.
    def render(bytes, size: 512, ext: "png")
      suffix = ext.to_s.match?(/\A[a-z0-9]{1,5}\z/) ? ".#{ext}" : ".img"
      Tempfile.create([ "img-in", suffix ]) do |fin|
        fin.binmode
        fin.write(bytes.b)
        fin.flush

        out_path = "#{fin.path}.thumb.png"
        begin
          _stdout, stderr, status = Open3.capture3(BIN, fin.path, "--size", "#{size}x#{size}", "-o", out_path)
          unless status.success? && File.exist?(out_path) && File.size?(out_path)
            raise RenderError, "vipsthumbnail failed (#{status.exitstatus}): #{stderr.to_s[0, 300]}"
          end

          { bytes: File.binread(out_path), content_type: "image/png", width: size, height: size }
        ensure
          File.delete(out_path) if File.exist?(out_path)
        end
      end
    rescue Errno::ENOENT => e
      raise RenderError, "vipsthumbnail not runnable: #{e.message}"
    end
  end
end
