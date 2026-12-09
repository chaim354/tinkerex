require "open3"
require "tempfile"

module Previews
  # SVG string -> PNG bytes via the `resvg` CLI (MPL-2.0/Apache, CLAUDE.md §9): one static binary,
  # no GPU, OpenGL/Mesa or headless browser. The one rasterise step for every 2D-vector thumbnail,
  # so they all come out as PNG, which the web layer can inline (an SVG could carry <script>).
  #
  # A box without the binary (RESVG_BIN) degrades the SVG/DXF/LightBurn renderers to
  # `unsupported` rather than crashing.
  module SvgRasterizer
    module_function

    RasterizeError = Class.new(StandardError)

    def bin = @bin ||= ENV.fetch("RESVG_BIN", "resvg")

    def reset_bin! = @bin = nil

    def available?
      # Running with no args prints usage + a non-zero exit; only a missing/inexecutable binary
      # raises ENOENT/EACCES.
      Open3.capture2e(bin)
      true
    rescue Errno::ENOENT, Errno::EACCES
      false
    end

    # The thumbnail stylesheet, injected into every render by default. A maker's laser/CAD source
    # sets a hairline stroke in real-world units, which collapses to a sub-pixel line in a 512 px
    # thumbnail and reads as an empty canvas. `non-scaling-stroke` pins the width to device pixels
    # and 1.5px makes it visible without changing the shape. It overrides a presentation-attribute
    # stroke-width (an inline style= would still win). Fill-only shapes are unaffected.
    #
    # A source with real stroke widths must opt out with `stylesheet: nil`. Gerber does: tracespace
    # writes each aperture's diameter as the stroke width, and this rule would flatten every trace
    # to one width and border the board's zero-width substrate and mask rects.
    STYLESHEET = "* { vector-effect: non-scaling-stroke; stroke-width: 1.5px; }\n".freeze

    # SVG bytes/string -> PNG bytes (a size×size raster; the SVG's preserveAspectRatio fits it).
    #
    # `stylesheet: nil` passes no `--stylesheet` flag at all, not an empty one: "resvg renders what
    # the SVG says", not "we override it with nothing".
    #
    # `timeout:` (seconds) runs resvg under a wall-clock limit; nil runs it with none. Pass one when
    # the SVG is something the job has not capped, as Gerber does. Previews::Subprocess holds the
    # argument and the mechanism.
    def to_png(svg, size: 512, stylesheet: STYLESHEET, timeout: nil)
      Tempfile.create([ "resvg-in", ".svg" ]) do |fin|
        fin.binmode
        fin.write(svg.to_s.b)
        fin.flush

        next rasterize(fin.path, size:, css_path: nil, timeout:) if stylesheet.nil?

        Tempfile.create([ "resvg-css", ".css" ]) do |fcss|
          fcss.write(stylesheet)
          fcss.flush
          rasterize(fin.path, size:, css_path: fcss.path, timeout:)
        end
      end
    rescue Errno::ENOENT, Errno::EACCES => e
      raise RasterizeError, "resvg not runnable: #{e.message}"
    end

    # One resvg invocation, so both `to_png` arms share the argv, the success check and the output
    # cleanup without creating a stylesheet tempfile the flagless arm never uses.
    def rasterize(in_path, size:, css_path:, timeout:)
      out_path = "#{in_path}.png"
      # An opaque white background, not transparent: the browser multiplies every thumbnail onto a
      # themed card (`Previews::Palette`), so the ground must be exactly white, and thin geometry
      # in the file's own (often black) colours needs a light ground in both themes.
      #
      # Bump each renderer drawn through here whose bytes move; a respelling that renders
      # byte-identical needs none. Drawn through here: Svg, Dxf, Lbrn2 and Mage (via Svg.rasterize),
      # TextThumb, HtmlThumb and Gerber.
      argv = [ bin, "--width", size.to_s, "--height", size.to_s, "--background", Palette::PAPER ]
      argv.push("--stylesheet", css_path) if css_path
      argv.push(in_path, out_path)

      _stdout, stderr, status =
        if timeout then Subprocess.capture(*argv, timeout:, error: RasterizeError, name: "resvg")
        else Open3.capture3(*argv)
        end
      unless status.success? && File.exist?(out_path) && File.size?(out_path)
        raise RasterizeError, "resvg failed (#{status.exitstatus}): #{stderr.to_s[0, 300]}"
      end
      File.binread(out_path)
    ensure
      File.delete(out_path) if out_path && File.exist?(out_path)
    end
  end
end
