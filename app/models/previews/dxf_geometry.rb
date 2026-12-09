module Previews
  # DXF (.dxf) -> the Measure view's geometry payload.
  #
  # `Dxf.each_geometry` does the reading and `Geometry` owns the payload's shape. This module only
  # puts the traversal's model-space output (points and curve descriptors) into the client's space
  # (millimetres, Y-down) and answers what colour each layer is.
  #
  # It uses the same traversal as the thumbnail, never a second parse that could drift from the
  # picture beside it (§14h). It takes the pairs this module already lexed, so the file is read
  # once per render.
  module DxfGeometry
    module_function

    # Which build of this file produced a stored payload; see `LbrnGeometry::FORMAT_REVISION`. A
    # change in the shared payload builder belongs in `Geometry::SHARED_REVISION` instead. A change
    # to `Dxf.each_geometry` also feeds the thumbnail, so it moves `Dxf::THUMBNAIL_REVISION` too.
    #
    #   1  original
    #   2  `Dxf.each_geometry` reads SPLINE, POLYLINE bulges and BLOCK/INSERT placement
    #   3  a degree-3 SPLINE carries its own cubics as a `"p"` descriptor (`Dxf.spline_curve`).
    #      This format's term, not the shared one: the helper did not change, this format's use of
    #      it did, and a shared bump would re-measure every .lbrn2, .mage and .svg payload.
    FORMAT_REVISION = 3

    # What `Enqueue` actually reads; see `Geometry::SHARED_REVISION`.
    PAYLOAD_REVISION = Geometry::SHARED_REVISION + FORMAT_REVISION

    # Returns { bytes:, content_type: } — the shape GeneratePreviewJob attaches.
    def render(dxf_bytes)
      Geometry.encode(build(dxf_bytes))
    end

    # One `unreadable` hash, handed to both: the traversal fills it while the block runs and
    # `Geometry.build` reads it after. Two hashes, or a snapshot at either end, silently drops the
    # `"u"` tally on every file.
    def build(dxf_bytes)
      pairs = Dxf.tokenize(dxf_bytes)
      scale = Dxf.mm_per_unit(pairs)
      colors = Dxf.layer_colors(pairs)
      unreadable = {}

      Geometry.build(colors: ->(layers) { layers.to_h { |l| [ l, colors[l] ] } }, unreadable:) do |out|
        Dxf.each_geometry(pairs, unreadable:) do |layer, points, closed, curve, object_id|
          out.add(layer:, points: to_client_space(points, scale), closed:, object_id:,
                  curve: curve_to_client_space(curve, scale))
        end
      end
    end

    # DXF model space -> the client's drawing space: scale to millimetres, then flip Y.
    #
    # Both steps happen here rather than in the traversal because the thumbnail needs the flip
    # without the scale (its viewBox is unit-agnostic). The flip is the same `-y` the SVG path
    # applies; without it every DXF would measure correctly and draw upside down.
    def to_client_space(points, scale)
      points.map { |(x, y)| [ x * scale, -y * scale ] }
    end

    # A DXF curve descriptor -> the payload's wire form, with the same scale and Y-flip as
    # `to_client_space`.
    #
    # A full-circle arc is encoded as an ellipse, never an `A`. `Dxf.arc_points` turns a0 == a1
    # into a 360-degree sweep whose start and end points are identical, and SVG omits an arc whose
    # endpoints coincide, so the exported shape would silently vanish. `Dxf.arc_svg` takes the
    # matching branch for the thumbnail; the two thresholds must stay identical.
    def curve_to_client_space(curve, scale)
      return nil if curve.nil?
      return Geometry.path_curve(to_client_segments(curve[:segments], scale)) if curve[:type] == :path

      cx = curve[:cx] * scale
      cy = -curve[:cy] * scale
      r = curve[:r] * scale
      return Geometry.ellipse_curve(cx, cy, r, r) if curve[:type] == :circle || curve[:sweep] >= 360

      # The Y-flip mirrors the start angle about the X axis and reverses the sweep: the
      # client-space start is -a0 and the sweep is -sweep (`Dxf.arc_points` resolves sweep as the
      # positive counter-clockwise run from a0 to a1). Spelled `(360 - a0) % 360` because
      # `-a0 % 360` answers -0.0 for a0 = 0.
      #
      # The negative delta is what makes the client's sweep flag 0, matching `Dxf.arc_svg`. A
      # positive delta draws the complementary arc: same endpoints, wrong side.
      Geometry.arc_curve(cx, cy, r, (360 - curve[:a0]) % 360, -curve[:sweep])
    end

    # A path's control points get exactly what `to_client_space` gives the points (scale, then the
    # Y-flip), or the drawn curve leaves the outline it was measured from. A control point missing
    # the flip is a well-formed wrong curve, and the thumbnail draws the descriptor instead of the
    # points, so nothing goes red.
    #
    # One scale, not two: unlike `SvgGeometry.scale_segments`, a DXF has a single `$INSUNITS`
    # factor for both axes. The command symbol is untouched, and `[:Z]` has no pairs.
    def to_client_segments(segments, scale)
      segments.map do |(cmd, *nums)|
        [ cmd, *nums.each_slice(2).flat_map { |(x, y)| [ x * scale, -y * scale ] } ]
      end
    end
  end
end
