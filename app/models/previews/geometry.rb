require "json"

module Previews
  # The one definition of the Measure payload, shared by every measurable format.
  #
  # It owns everything about the payload that is not format-specific (the wire shape, the
  # drawing-only thinning, the circularity test, the job box), so the formats differ only in how
  # they read their own file, never in what a measurement means. Do not copy it per format: a ⌀
  # that means one thing on a LightBurn file and another on a DXF is worse than none (§14h).
  #
  # Each format supplies a traversal and nothing else:
  #
  #   Geometry.build(colors: ->(layers) { ... }) do |out|
  #     out.add(layer:, points:, closed:, image:, object_id:, curve: nil)
  #   end
  #
  # `curve:` is optional and drawing-only; see `ellipse_curve`.
  #
  # `points` must already be in millimetres, in the client's Y-down space. Unit resolution is the
  # format's job because only the format knows where its units are recorded; this module would be
  # taking a scale factor it could never validate.
  module Geometry
    module_function

    # The wire contract, checked by measure_controller.js against its own copy of this number.
    # Bump only when the payload's shape changes in a way the shipped client cannot read, and bump
    # both files together. One number for all formats: the client has one parser.
    SCHEMA_VERSION = 1

    # How far the drawn line may stray from the real contour, in mm. Thinning is bounded by this
    # and by nothing else; see `simplify`. 0.01 mm is well below a hobby laser's accuracy and kerf.
    #
    # Never thin by position in the array (e.g. "keep every third point"). Every format flattens
    # curves into a mix of curve samples and true vertices; a straight segment contributes one
    # point that is a vertex, so it shifts every later index, and a positional scheme then cuts
    # corners off.
    SIMPLIFY_TOLERANCE = 0.01

    # Circularity, for the readout's diameter. The point-count floor is not redundant with the
    # radius test: a square's corners are all equidistant from its centre, so the radius test alone
    # calls every square round. Accepted: a genuine 16-gon reports as round.
    MIN_CIRCLE_POINTS = 12
    CIRCLE_TOLERANCE = 0.02

    # mm, to 0.01.
    PRECISION = 2

    # A degree is not a millimetre, so an arc's two angles do not round at PRECISION. An angle error
    # ε moves a point by r·ε, so 0.005° is 0.087 mm at r = 1000, less accurate than the points the
    # descriptor rides beside. Six places is 1e-8 mm at r = 1000.
    ANGLE_PRECISION = 6

    # The wire form of a curve descriptor has one definition, here; a format supplies only the
    # numbers, so `["e", ...]` is not spelled in three format modules that must agree.
    #
    # Already in client space (mm, Y-down): `measure_controller.js` branches on no file type and
    # must not learn what a DXF Y-flip is.
    #
    # A drawing hint, never a measurement. `b`, `d` and the job box come from the full-resolution
    # points; a client ignoring `"g"` reports identical numbers.
    #
    # Nothing infers a descriptor from the points. A shape gets one because the file declared
    # <Ellipse> / CIRCLE / ARC / <circle>, never because it measured round: `diameter`'s 16-gon
    # leniency must stay confined to the `d` label and never substitute a circle for a designed
    # polygon in exported geometry.
    def ellipse_curve(cx, cy, rx, ry)
      [ "e", *[ cx, cy, rx, ry ].map { |v| v.round(PRECISION) } ]
    end

    # Centre + start angle + signed sweep, not resolved SVG `A` endpoints, because endpoint
    # parameterisation is ill-conditioned near a half-turn: an endpoint error δ moves the centre by
    # about sqrt(2rδ), over a millimetre at r = 200 on a 180° slot end cap. The client resolves the
    # endpoints itself at full precision. More decimals is not a fix. `dxf_geometry_test.rb` pins
    # the drawn geometry rather than the five numbers.
    #
    # `a0` and `delta` are degrees in client space, already through the format's Y-flip. The sign
    # of `delta` is the sweep direction; the client reads both SVG flags off it alone
    # (large = |delta| > 180, sweep-flag = delta > 0).
    def arc_curve(cx, cy, r, a0, delta)
      [ "a", *[ cx, cy, r ].map { |v| v.round(PRECISION) },
             *[ a0, delta ].map { |v| v.round(ANGLE_PRECISION) } ]
    end

    # The form for a contour the file described with curves that are not a primitive (a LightBurn
    # `B` segment, an SVG `C`/`S`/`Q`/`T`/`A`): an absolute path of `M`/`L`/`C`/`Z` and nothing
    # else, in client space, each number rounded at PRECISION.
    #
    # Cubics only, because every input reduces to one: `B` is a cubic, `S`/`T` reflect into one,
    # `Q` converts exactly, and an `A` becomes a bounded number of cubics. One segment kind means
    # every affine placement, including a non-uniform scale the `"e"` form cannot express, is a
    # transform of control points.
    #
    # Well-conditioned under rounding, unlike an arc: a cubic is a convex combination of its four
    # points, so rounding a control point by δ moves the curve by at most δ.
    #
    # A `d` string rather than a segment array: smaller on the wire and set directly as a geometry
    # attribute. It is safe because this takes parsed numbers, never text, and has no `#{}`, so no
    # filename or file bytes can reach the output. `lbrn_geometry_test.rb` asserts every emitted
    # `d` matches the command-and-number grammar.
    # `[[:M, x, y], [:L, x, y], [:C, x1, y1, x2, y2, x, y], [:Z]]` in, `["p", "M …"]` out.
    def path_curve(segments)
      [ "p", segments.map { |(cmd, *nums)| [ cmd, *nums.map { |v| coord(v) } ].join(" ") }.join(" ") ]
    end

    # A coordinate in as few bytes as rounding allows: no trailing `.0` on a whole number (it adds
    # up on curve-heavy files), and no `-0.0` written into a geometry attribute.
    def coord(value)
      rounded = value.round(PRECISION)
      whole = rounded.to_i
      (whole == rounded ? whole : rounded).to_s
    end

    # A change in this file changes every format's output, so it must bump every format's
    # PAYLOAD_REVISION. `Enqueue` compares a stored artifact's `renderer_revision` with the current
    # one, and a finished design's content never changes, so a missed bump serves the old
    # algorithm's output forever. Each format's number is `SHARED_REVISION + its own`, so bumping
    # this moves them all. A revision once deployed is spent, even if the change is reverted.
    #
    # The rule cuts on what a format emits, not on which file was edited. Bump this for a change
    # that alters every format's output (`simplify`, rounding, the job box). An additive helper,
    # such as `path_curve`, moves no format's bytes until that format calls it; the format that
    # starts calling it bumps its own term. `GeometryTest`'s absolute-value pins catch a bump in
    # the wrong place.
    #   1  shapes gained the optional `g` curve descriptor (Collector#add's `curve:`)
    SHARED_REVISION = 1

    # `GeometryTest` asserts this list matches the renderers that build a geometry payload, so a
    # new format cannot be added without picking up the shared term above.
    REVISIONED_BY = %w[LbrnGeometry DxfGeometry SvgGeometry].freeze

    # A running bbox, in mm, reported as the payload's job box. One per document, and one per
    # page when a format has pages.
    class Box
      def initialize
        @min_x = @min_y = Float::INFINITY
        @max_x = @max_y = -Float::INFINITY
      end

      def add(x0, y0, x1, y1)
        @min_x = x0 if x0 < @min_x
        @min_y = y0 if y0 < @min_y
        @max_x = x1 if x1 > @max_x
        @max_y = y1 if y1 > @max_y
      end

      def job
        return { "w" => 0.0, "h" => 0.0, "x" => 0.0, "y" => 0.0 } if @min_x == Float::INFINITY

        { "w" => (@max_x - @min_x).round(PRECISION), "h" => (@max_y - @min_y).round(PRECISION),
          "x" => @min_x.round(PRECISION), "y" => @min_y.round(PRECISION) }
      end
    end

    # Collects one contour at a time from a format's traversal. Not a bare Array because it also
    # tracks the running document bbox, which must be computed from full-resolution points.
    class Collector
      attr_reader :shapes

      def initialize
        @shapes = []
        @box = Box.new
        @page_boxes = Hash.new { |boxes, page| boxes[page] = Box.new }
      end

      # One measurable contour. `points` are [[x, y], ...] in mm.
      #
      # A contour of fewer than two points is dropped rather than rejected: a degenerate shape is
      # ordinary in a real file and must not fail the render. It still consumed its object_id, so
      # ids are never dense (see `Lbrn2.each_geometry`).
      #
      # `page:` is which page of a multi-page file the contour is on, or nil for a format or
      # file without pages; nil writes no `"pg"` key, so a one-page payload is unchanged.
      def add(layer:, points:, closed:, object_id:, image: false, curve: nil, page: nil)
        return if points.length < 2

        xs = points.map(&:first)
        ys = points.map(&:last)
        x0, y0, x1, y1 = xs.min, ys.min, xs.max, ys.max
        @box.add(x0, y0, x1, y1)
        @page_boxes[page].add(x0, y0, x1, y1) unless page.nil?

        entry = {
          "o" => object_id,
          "c" => layer,
          "b" => [ x0, y0, x1, y1 ].map { |v| v.round(PRECISION) },
          "k" => closed ? 1 : 0,
          "i" => image ? 1 : 0,
          "p" => Geometry.simplify(points).map { |(x, y)| [ x.round(PRECISION), y.round(PRECISION) ] }
        }
        # Every measurement comes from the full-resolution points; thinning is drawing-only and
        # must never move a reported number. Thinning first would silently under-report curves,
        # and a small hole would drop below MIN_CIRCLE_POINTS and lose its diameter.
        d = Geometry.diameter(points, closed, x0, y0, x1, y1)
        entry["d"] = d.round(PRECISION) if d
        # Absent rather than null when a format has no exact primitive to offer.
        entry["g"] = curve if curve
        entry["pg"] = page unless page.nil?

        @shapes << entry
      end

      # The whole document's box, or one page's. A page nothing was drawn on reports the same
      # zero box an empty document does.
      def job_box(page: nil) = page.nil? ? @box.job : @page_boxes[page].job

      # The distinct layer keys this document actually drew, in first-seen order: what a
      # `colors:` resolver is asked about, so the map holds only what the client paints with.
      def layers = @shapes.filter_map { |s| s["c"] }.uniq
    end

    # Run a format's traversal and assemble the payload.
    #
    # `colors:` is a callable taking the used layer keys and returning { key => "#rrggbb" }, or
    # nil. Sent from the server rather than looked up in the client so a palette has one
    # definition, and a file that overrides a layer's colour is honoured.
    #
    # `unreadable:` names and counts what the format could not draw. A skipped entity never
    # reaches `add`, so it is absent from the bbox too, and the job size would silently describe a
    # subset of the file. Absent from the payload when empty; the client's check is truthiness.
    #
    # It is read after the yield, and that ordering is the mechanism: a format hands in an empty
    # hash that its traversal fills while the block runs (see `DxfGeometry.build`). Snapshotting
    # it at the top of this method emits nothing on every file, silently.
    #
    # `pages:` is a multi-page file's page names, in order, and `page:` the one it was saved on.
    # The payload then carries `"pages"` (each name and job box) and `"page"`, and every shape a
    # `"pg"` index. The top-level `"job"` stays the union of every shape. Absent for a one-page
    # file, so its payload is unchanged. Additive, so not a SCHEMA_VERSION bump; a format that
    # passes pages bumps its own revision.
    def build(colors: nil, unreadable: nil, pages: nil, page: nil)
      out = Collector.new
      yield out

      payload = { "v" => SCHEMA_VERSION,
                  "job" => out.job_box,
                  "colors" => (colors&.call(out.layers) || {}).compact,
                  "shapes" => out.shapes }
      payload["u"] = unreadable if unreadable&.any?
      if pages && pages.length > 1
        payload["pages"] = pages.each_with_index.map { |name, i| { "name" => name, "job" => out.job_box(page: i) } }
        payload["page"] = page || 0
      end
      payload
    end

    # Returns { bytes:, content_type: } — the shape GeneratePreviewJob attaches.
    def encode(payload) = { bytes: JSON.generate(payload), content_type: "application/json" }

    # Ramer-Douglas-Peucker: keep the point FARTHEST from the current chord, recurse on both
    # halves, discard anything within SIMPLIFY_TOLERANCE of the line it would sit on.
    #
    # It selects by geometric error, not position, so it cannot care whether a point came from a
    # straight op or a curve op. A corner is the farthest point from any chord spanning it, so
    # corners are kept by construction.
    #
    # Iterative with an explicit stack on purpose: the recursive form recurses to the contour's
    # length on a nearly-degenerate contour, and real contours run to thousands of points.
    #
    # First and last points are always kept, so a closed contour still closes.
    def simplify(points)
      return points if points.length < 3

      keep = Array.new(points.length, false)
      keep[0] = keep[-1] = true
      stack = [ [ 0, points.length - 1 ] ]

      until stack.empty?
        first, last = stack.pop
        next if last <= first + 1

        far_i = nil
        far_d = SIMPLIFY_TOLERANCE
        ((first + 1)...last).each do |i|
          d = point_segment_distance(points[i], points[first], points[last])
          if d > far_d
            far_d = d
            far_i = i
          end
        end
        next if far_i.nil?

        keep[far_i] = true
        stack.push([ first, far_i ], [ far_i, last ])
      end

      points.each_with_index.filter_map { |p, i| p if keep[i] }
    end

    # Distance from `point` to the SEGMENT ab — not to the infinite line, which would report a
    # point beyond either end as closer than it is and let `simplify` discard a real extreme.
    def point_segment_distance(point, seg_a, seg_b)
      px, py = point
      ax, ay = seg_a
      bx, by = seg_b
      dx = bx - ax
      dy = by - ay
      # A degenerate chord is ordinary, not bad data: a closed contour starts with first == last,
      # so the very first call always has one.
      return Math.hypot(px - ax, py - ay) if dx.abs < 1e-12 && dy.abs < 1e-12

      t = ((((px - ax) * dx) + ((py - ay) * dy)) / ((dx * dx) + (dy * dy))).clamp(0.0, 1.0)
      Math.hypot(px - (ax + (t * dx)), py - (ay + (t * dy)))
    end

    # The contour's diameter in mm when it is round, else nil. See MIN_CIRCLE_POINTS.
    #
    # Measured from the bbox centre, not the centroid: a closed contour repeats its first point, so
    # a centroid is biased toward that vertex.
    def diameter(points, closed, x0, y0, x1, y1)
      return nil unless closed && points.length >= MIN_CIRCLE_POINTS

      width = x1 - x0
      height = y1 - y0
      return nil if width <= 0 || height <= 0

      cx = (x0 + x1) / 2.0
      cy = (y0 + y1) / 2.0
      radii = points.map { |(x, y)| Math.hypot(x - cx, y - cy) }
      mean = radii.sum / radii.length
      return nil if mean <= 0
      return nil if radii.any? { |r| ((r - mean) / mean).abs > CIRCLE_TOLERANCE }

      (width + height) / 2.0
    end
  end
end
