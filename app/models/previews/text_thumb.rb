module Previews
  # Text file (every extension in FileAttachment::TEXT_EXTENSIONS) -> a "document" PNG grid
  # thumbnail: the file's first lines in monospace, the palette's ink on a white page
  # (`Previews::Palette`; the page must be exactly `PAPER` to multiply onto the card). Rasterised
  # through SvgRasterizer, so no new binary; the image ships DejaVu fonts and fontconfig for the
  # glyphs. The detail view shows the text itself.
  module TextThumb
    module_function

    # Derived from the one vocabulary, never listed here (§14d), so the grid and
    # `FilesController#preview_kind` cannot disagree about what is text.
    #
    # A text extension with a richer renderer is not this renderer's to claim: `Registry` merges
    # its format table over these, and `renderer_contract_test.rb` goes red on a shadowed claim.
    # `html` (HtmlThumb) is subtracted here for that reason.
    EXTENSIONS = (FileAttachment::TEXT_EXTENSIONS - Previews::HtmlThumb::EXTENSIONS).freeze

    MAX_LINES = 16
    MAX_COLS  = 46 # ~fits a 512px page at the font size below; longer lines clip at the edge

    # Which build of this renderer produced a stored thumbnail (§14h). Text is the bulk of most
    # libraries and a finished file never changes, so a picture change with no bump here is served
    # from the old render forever.
    #
    #   1 -> (undeclared, `Enqueue::BASE_REVISION`) white page, cool `#1c2230` ink
    #   2 -> the palette's ink on paper: `Palette::PAPER` and `Palette::INK`
    #   3 -> spent: a reverted look was deployed at 3, and its rows still say 3. The next bump is
    #        4; returning to 3 would serve the reverted look as current (thumbnail_revision_test.rb's
    #        BURNED table).
    THUMBNAIL_REVISION = 2

    # One kind (`thumbnail`); the signature matches the measurable renderers' so
    # `Enqueue.revision_for` has one way to ask.
    def payload_revision(_kind) = THUMBNAIL_REVISION

    def available? = Previews::SvgRasterizer.available?

    # size×size PNG of the file's first lines. Returns { bytes:, content_type:, width:, height: }.
    def render(bytes, size: 512)
      png = Previews::SvgRasterizer.to_png(to_svg(bytes, size), size:)
      { bytes: png.b, content_type: "image/png", width: size, height: size }
    end

    def to_svg(bytes, size)
      pad = (size * 0.055).round
      fs  = [ (size / 30.0).round, 1 ].max # font size
      lh  = (fs * 1.45).round              # line height
      rows = text_lines(bytes).each_with_index.map do |line, i|
        %(<text x="#{pad}" y="#{pad + fs + i * lh}">#{xml_escape(line)}</text>)
      end.join
      <<~SVG
        <svg xmlns="http://www.w3.org/2000/svg" width="#{size}" height="#{size}" viewBox="0 0 #{size} #{size}">
        <rect width="#{size}" height="#{size}" fill="#{Palette::PAPER}"/>
        <g font-family="DejaVu Sans Mono, monospace" font-size="#{fs}" fill="#{Palette::INK}" xml:space="preserve">#{rows}</g>
        </svg>
      SVG
    end

    # First MAX_LINES lines, each clipped to MAX_COLS: tabs expanded, control chars dropped (by
    # codepoint, keeping normal printable text), coerced to valid UTF-8 (a maker's file may be
    # latin-1 or binary-ish).
    def text_lines(bytes)
      text = bytes.to_s.dup.force_encoding("UTF-8")
      text = text.scrub("?") unless text.valid_encoding?
      text.split("\n", MAX_LINES + 1).first(MAX_LINES).map do |line|
        printable = line.tr("\t", "  ").chars.reject { |c| c.ord < 32 || c.ord == 127 }.join
        printable[0, MAX_COLS].to_s
      end
    end

    def xml_escape(str)
      str.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;").gsub('"', "&quot;")
    end
  end
end
