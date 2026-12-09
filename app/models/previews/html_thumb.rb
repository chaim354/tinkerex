module Previews
  # An HTML file's grid thumbnail is one fixed drawing, not its source: an ink browser window with
  # an orange `</>`. A page's first lines say nothing about what it draws, and a real screenshot
  # would mean running the page on the server.
  #
  # It never reads the bytes; `render` takes them only because every renderer does.
  #
  # Drawn on a pure-white ground (Palette::PAPER: the card's colour comes through by multiply) and
  # rasterised by the same resvg step as TextThumb, in a face the image already ships.
  module HtmlThumb
    module_function

    # Derived from the one vocabulary (§14d), and claimed over TextThumb: Registry merges
    # FORMAT_RENDERERS on top, and TextThumb::EXTENSIONS subtracts this list.
    EXTENSIONS = FileAttachment::HTML_EXTS

    # Decoration of this one drawing, not palette colours: the second and third title-bar dots.
    AMBER = "#e0a526".freeze
    SAGE = "#6b8f5e".freeze

    # Never 1, 2 or 3 (§14h): HTML tiles were once drawn by TextThumb, whose stored rows carry
    # those revisions, and a row is current when its revision equals the renderer's, so reusing one
    # serves a source-text picture forever. `thumbnail_revision_test.rb`'s BURNED table holds them.
    THUMBNAIL_REVISION = 4

    def payload_revision(_kind) = THUMBNAIL_REVISION

    def available? = Previews::SvgRasterizer.available?

    # size×size PNG of the drawing. Returns { bytes:, content_type:, width:, height: }.
    #
    # `stylesheet: nil`: the rasterizer's default pins every stroke to a hairline for CAD sources,
    # and this drawing's stroke widths are real. Pinned in html_thumb_test.rb.
    def render(_bytes, size: 512)
      png = Previews::SvgRasterizer.to_png(to_svg(size), size:, stylesheet: nil)
      { bytes: png.b, content_type: "image/png", width: size, height: size }
    end

    # The `</>` is strokes, never a <text>: a glyph is whatever face the box resolves.
    def to_svg(size)
      <<~SVG
        <svg xmlns="http://www.w3.org/2000/svg" width="#{size}" height="#{size}" viewBox="0 0 512 512">
        <rect width="512" height="512" fill="#{Palette::PAPER}"/>
        <rect x="76" y="112" width="360" height="292" rx="30" fill="#{Palette::PAPER}" stroke="#{Palette::INK}" stroke-width="16"/>
        <line x1="76" y1="176" x2="436" y2="176" stroke="#{Palette::INK}" stroke-width="12"/>
        <circle cx="120" cy="144" r="11" fill="#{Palette::ACCENT}"/>
        <circle cx="154" cy="144" r="11" fill="#{AMBER}"/>
        <circle cx="188" cy="144" r="11" fill="#{SAGE}"/>
        <g fill="none" stroke="#{Palette::ACCENT}" stroke-width="22" stroke-linecap="round" stroke-linejoin="round">
        <polyline points="208,250 162,292 208,334"/>
        <line x1="276" y1="238" x2="236" y2="346"/>
        <polyline points="304,250 350,292 304,334"/>
        </g>
        </svg>
      SVG
    end
  end
end
