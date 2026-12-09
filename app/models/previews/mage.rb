module Previews
  # MillMage (`.mage`) → thumbnail PNG + a parsed CNC "recipe".
  #
  # `.mage` is MillMage's CNC project format (`<MillMageProject>` XML). Like LightBurn it embeds its
  # own full-colour render as a base64 PNG thumbnail, and that is preferred.
  #
  # Its geometry dialect is LightBurn's (`<XForm>` child elements, real-style vert lists,
  # VertID/PrimID instancing, L/B/LineClosed prims), so `Lbrn2`'s walker is reused, never copied.
  # What differs is everything around the geometry (`OpIndex`/`LayerIndex` instead of `CutIndex`,
  # `<Operation>`/`<ToolDef>` instead of `<CutSetting>`), which is why the recipe lives in its own
  # `MageMetadata`.
  module Mage
    module_function

    NoThumbnail = Class.new(StandardError)

    EXTENSIONS = %w[mage].freeze

    # Unconditionally true, as Lbrn2's is, and deliberately not `Svg.available?`: the
    # embedded-thumbnail path needs no toolchain and is the path every real file takes.
    def available? = true

    # Which build of this renderer produced a stored artifact; see `Enqueue.revision_for`. Per kind,
    # so bumping the geometry payload does not re-render every MillMage thumbnail.
    #
    # The geometry arm delegates to LbrnGeometry's number rather than declaring one, because a
    # .mage payload is exactly what that module builds; a second constant could drift from the
    # code that produces the bytes.
    #
    #   1  original (thumbnail)
    #   2  multi-page files: pages and per-page sizes in the panel, and the outline fallback draws
    #      the saved page alone (see Lbrn2.pages)
    THUMBNAIL_REVISION = 2

    def payload_revision(kind)
      kind == "geometry" ? Previews::LbrnGeometry::PAYLOAD_REVISION : THUMBNAIL_REVISION
    end

    # `kind` selects the artifact, as in Lbrn2. "geometry" is a JSON payload for the Measure view,
    # not an image.
    #
    # No `available_for?` here, as in Lbrn2 (only Svg and Dxf define one): `available?` is already
    # always true, so there is nothing to relax. The SVG fallback checks for resvg itself, in
    # `outline_thumbnail`.
    def render(mage_bytes, size: 512, kind: "thumbnail")
      return Previews::LbrnGeometry.render(mage_bytes) if kind == "geometry"

      meta = Previews::MageMetadata.parse(mage_bytes)
      img = Previews::EmbeddedThumbnail.extract(mage_bytes) || outline_thumbnail(mage_bytes, size:)
      img.merge(metadata: meta)
    end

    # The fallback is the SVG path, so without resvg it stays the terminal `NoThumbnail` rather
    # than raising something the job would have to classify. Named for what it produces, not
    # `geometry`, which in this file means the JSON payload.
    def outline_thumbnail(mage_bytes, size:)
      raise NoThumbnail, "MillMage file has no embedded thumbnail" unless Previews::Svg.available?

      Previews::Svg.rasterize(Previews::Lbrn2.to_svg(mage_bytes, size:), size:)
    end
  end
end
