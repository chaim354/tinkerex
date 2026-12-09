module Previews
  # LightBurn (.lbrn/.lbrn2) and MillMage (.mage) -> the Measure view's geometry payload.
  #
  # The second artifact derived from one project file, beside the thumbnail: a measuring client
  # needs coordinates, and the thumbnail is the app's own embedded PNG with no mapping back to mm.
  #
  # One module for both formats because they share a geometry dialect (the same reason `Mage`
  # renders through `Lbrn2.to_svg`). They differ, for this payload, only in where a layer's colour
  # comes from (see `colors_for`).
  #
  # Built on `Lbrn2.each_geometry`, never a private walk (§14h's one-traversal rule): a second
  # copy inherits every dialect bug independently, and a file could render one way and report a
  # size computed from other geometry. The test that this payload's bboxes union to
  # `Lbrn2.job_size` keeps them tied. The payload's shape lives in `Geometry`.
  module LbrnGeometry
    module_function

    # Which build of this file produced a stored payload. Bump on any change here that alters the
    # output: `Enqueue` compares PAYLOAD_REVISION with `previews.renderer_revision` and re-renders
    # what no longer matches. A change in `Geometry` is not one of these; it has its own term.
    #
    # Not `Geometry::SCHEMA_VERSION`, which says whether the client can parse a payload. This says
    # whether the server should still serve one; a change can move every coordinate and no key.
    #
    #   1  index-stride thinning
    #   2  error-bounded simplification against SIMPLIFY_TOLERANCE
    #   3  carries per-layer colours so the Measure view draws in LightBurn's palette
    #   4  a MillMage shape's layer reads from OpIndex
    #   5  a bezier contour carries the `"p"` descriptor (the file's own cubics). Not a shared bump:
    #      an additive helper is versioned by its callers (`Geometry::SHARED_REVISION`).
    #   6  multi-page files carry `"pages"`/`"page"` and a `"pg"` per shape. A one-page payload's
    #      bytes do not move. Not a shared bump: only this format passes `pages:`.
    FORMAT_REVISION = 6

    # What `Enqueue` actually reads; see `Geometry::SHARED_REVISION`. Mage delegates to this
    # constant, so .mage moves with it.
    PAYLOAD_REVISION = Geometry::SHARED_REVISION + FORMAT_REVISION

    # Returns { bytes:, content_type: } — the shape GeneratePreviewJob attaches.
    def render(bytes)
      Geometry.encode(build(Lbrn2.parse_document(bytes)))
    end

    def build(doc)
      # A rootless document is the condition Lbrn2.to_svg raises ParseError for, and this artifact
      # must match it. Without the check a corrupt upload becomes a ready Measure view claiming
      # "No measurable geometry". A document with a root but no shapes is a different, honest
      # case that reaches the empty payload by walking; do not collapse the two.
      raise Lbrn2::ParseError, "not a LightBurn project" if doc.root.nil?

      # A one-page file passes no pages: `Geometry.build` would drop a one-name list anyway, but
      # not a `"pg" => 0` on every shape.
      names = Lbrn2.pages(doc).map(&:name)
      paged = names.length > 1

      Geometry.build(colors: colors_for(doc), pages: (names if paged), page: Lbrn2.current_page(doc)) do |out|
        # `ellipse` is already in client space, unlike DxfGeometry's: `each_geometry` yields
        # points with the affine and Y-flip applied, and `Lbrn2.ellipse_from` derives the
        # descriptor from those points, so a transform here would flip twice. `Lbrn2` suppresses
        # the descriptor for a rotated XForm (`axis_aligned?`).
        #
        # One descriptor per contour: an <Ellipse> yields an ellipse and no segments, a <Path>
        # segments and no ellipse, so the `||` never chooses. A third form would have to decide
        # its ordering here.
        Lbrn2.each_geometry(doc) do |cut, points, closed, ellipse, image, object_id, segments, page|
          out.add(layer: cut, points:, closed:, image: !image.nil?, object_id:,
                  curve: (ellipse && Geometry.ellipse_curve(*ellipse)) ||
                         (segments && Geometry.path_curve(segments)),
                  page: (page if paged))
        end
      end
    end

    # The one place the two formats diverge, and the divergence is a refusal.
    #
    # A LightBurn layer's colour comes from the file's `<CutSetting>` where it has one, else from
    # `LAYER_PALETTE`, recovered from real exports' embedded thumbnails.
    #
    # MillMage gets no colours, on purpose. It is a different application, we have no measurements
    # of its palette and its `<Operation>` carries no colour field, so painting it in LightBurn's
    # colours would be a claim nothing supports. The client falls back to black. Colour is
    # cosmetic, so refusing costs a monochrome drawing; guessing costs a drawing that lies (§14h).
    #
    # Detected by the root element, not the extension, so a future MillMage file with
    # `<CutSetting>`-shaped elements cannot silently acquire LightBurn's palette.
    def colors_for(doc)
      return nil if doc.root&.name == "MillMageProject"

      lambda do |layers|
        # Resolved once, not per layer: `cut_colors` walks every CutSetting element.
        from_file = Lbrn2.cut_colors(doc)
        layers.to_h { |cut| [ cut, from_file[cut] || Lbrn2.layer_color(cut) ] }
      end
    end
  end
end
