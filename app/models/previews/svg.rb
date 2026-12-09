module Previews
  # SVG (`.svg`) -> PNG thumbnail.
  #
  # Never served verbatim: the web layer treats user SVG as an XSS vector (it can carry <script>),
  # and the grid wants one raster type. Dxf, Lbrn2 and Mage build an SVG and delegate to
  # `rasterize`, the single 2D-vector rasterise point.
  #
  # A box without resvg degrades .svg/.dxf/.lbrn thumbnails to `unsupported`.
  module Svg
    module_function

    EXTENSIONS = %w[svg].freeze

    def available? = Previews::SvgRasterizer.available?

    # The Measure payload needs no rasterizer (see `Registry.available_for?`), so a box without
    # resvg still measures. `available?` stays the thumbnail's answer.
    def available_for?(kind) = kind == "geometry" || available?

    # Which build produced a stored artifact; see `Enqueue.revision_for`. Per kind, so bumping the
    # measure payload does not re-rasterize every SVG thumbnail.
    #
    #   1  original (thumbnail)
    #   2  the row stores the drawing's size (Previews::Dimensions) for the facts list and the
    #      Material estimate tool. The picture's bytes do not move; the bump is for the metadata.
    THUMBNAIL_REVISION = 2

    def payload_revision(kind)
      kind == "geometry" ? Previews::SvgGeometry::PAYLOAD_REVISION : THUMBNAIL_REVISION
    end

    # `kind` selects the artifact, as in Lbrn2, Mage and Dxf. The geometry arm does not need resvg,
    # which is why the job asks `available_for?`.
    #
    # The thumbnail of an .svg carries its drawing's size (`Dimensions.metadata_for`, which never
    # raises). Only this entry adds it; formats that generate an SVG call `rasterize` below.
    def render(svg_bytes, size: 512, kind: "thumbnail")
      return Previews::SvgGeometry.render(svg_bytes) if kind == "geometry"

      rasterize(svg_bytes, size:).merge(metadata: Previews::Dimensions.metadata_for(svg_bytes, ext: "svg"))
    end

    # The bare rasterize, and the delegate target for Dxf, Lbrn2 and Mage. It carries no metadata
    # and must not: a size measured off a generated document describes that document (resolved
    # units, a bed frame), not the file the row belongs to. Each delegate states its own.
    def rasterize(svg_bytes, size: 512)
      png = Previews::SvgRasterizer.to_png(svg_bytes, size:)
      { bytes: png.b, content_type: "image/png", width: size, height: size }
    end
  end
end
