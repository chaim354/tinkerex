require "open3"
require "tempfile"

module Previews
  # PDF -> page-1 PNG grid thumbnail via the bundled `pdfium` binary (klippa pdfium-cli: MIT wrapper
  # + BSD-3 pdfium, CLAUDE.md §9). The self-contained WASM build embeds pdfium, so there is no
  # shared library to ship and no GPL/AGPL PDF stack (poppler/mupdf/ghostscript).
  #
  # Grid thumbnail only: the detail view embeds the whole PDF for the browser's own viewer.
  #
  # A box without the binary (PDFIUM_BIN) degrades PDF to `unsupported`.
  module Pdf
    module_function

    RenderError = Class.new(StandardError)

    # `.ai` is a PDF when Illustrator saved it with "Create PDF Compatible File" (its default), and
    # only then. The extension cannot tell that from a PostScript save, so the bytes decide (below).
    #
    # Thumbnail only: `FilesController#preview_kind` answers `:thumbnail` for `.ai`, not `:pdf`,
    # because a browser handed bytes named `.ai` downloads them rather than viewing them.
    EXTENSIONS = %w[pdf ai].freeze

    # At byte 0, where the PDF spec puts the header. A tolerant scan of the first kilobyte was
    # refused: it buys a file nobody produces and blurs what this renderer accepts.
    MAGIC = "%PDF-".b.freeze

    BIN = ENV.fetch("PDFIUM_BIN", "pdfium").freeze

    def available?
      Open3.capture2e(BIN, "--version")
      true
    rescue Errno::ENOENT, Errno::EACCES
      false
    end

    # Page 1 → a size×size-bounded PNG (aspect preserved). Returns { bytes:, content_type:, width:, height: }.
    def render(pdf_bytes, size: 512)
      # Unsupported, not failed: Enqueue retries `failed`, so a PostScript `.ai` would re-render
      # forever under an error badge. `unsupported` is terminal. Checked on the bytes, not the
      # extension, so a `.pdf` that is not a PDF gets the same terminal state.
      unless pdf_bytes.to_s.b.start_with?(MAGIC)
        raise ::GeneratePreviewJob::Unsupported,
              "not a PDF (no %PDF- header at byte 0) — an Illustrator file saved without " \
              "PDF compatibility, or a file whose extension is wrong"
      end

      Tempfile.create([ "pdf-in", ".pdf" ]) do |fin|
        fin.binmode
        fin.write(pdf_bytes.b)
        fin.flush

        out_path = "#{fin.path}.png"
        begin
          _stdout, stderr, status = Open3.capture3(
            BIN, "render", fin.path, out_path,
            "--pages", "first", "--file-type", "png",
            "--max-width", size.to_s, "--max-height", size.to_s
          )
          unless status.success? && File.exist?(out_path) && File.size?(out_path)
            raise RenderError, "pdfium failed (#{status.exitstatus}): #{stderr.to_s[0, 300]}"
          end

          { bytes: File.binread(out_path), content_type: "image/png", width: size, height: size }
        ensure
          File.delete(out_path) if File.exist?(out_path)
        end
      end
    rescue Errno::ENOENT => e
      raise RenderError, "pdfium not runnable: #{e.message}"
    end
  end
end
