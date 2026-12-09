require "nokogiri"

module Previews
  # SVG (.svg) -> the Measure view's geometry payload.
  #
  # The one format where the Measure view and the thumbnail do not share a traversal: the
  # thumbnail is rasterised by resvg, an external renderer we should not reimplement, so this is
  # necessarily a second, independent reading. resvg understands the whole format and this the
  # geometry subset below, so a file using something outside it measures fewer shapes than the
  # picture shows; the client reports the shape count it received.
  #
  # Deliberately not parsed, because reading it wrong is worse than not reading it:
  #   * `<text>`: needs font metrics and shaping; it contributes nothing rather than a guessed box.
  #   * `<use>`: would need href resolution into `<defs>` plus its own transform stack. A real
  #     gap: an Inkscape clone measures as absent.
  #   * clip paths and masks: they remove geometry. Ignoring them measures the shape the author
  #     drew, too much rather than too little.
  module SvgGeometry
    module_function

    # Which build of this file produced a stored payload; see `LbrnGeometry::FORMAT_REVISION`. A
    # change in the shared payload builder belongs in `Geometry::SHARED_REVISION` instead.
    #
    #   1  original
    #   2  a `<path>`'s curves carry the `"p"` descriptor instead of flattening to chords (this
    #      format's bump, not the shared term; see `Geometry::SHARED_REVISION`)
    #   3  an SVG with no `viewBox` measures in CSS px whatever unit its `width` is written in.
    #      See `scale`.
    FORMAT_REVISION = 3

    # What `Enqueue` actually reads; see `Geometry::SHARED_REVISION`.
    PAYLOAD_REVISION = Geometry::SHARED_REVISION + FORMAT_REVISION

    # The only elements this walk recurses into: an allowlist, deliberately not a skip-list.
    # Everything else is reached only through `contours_for`, which draws what it knows. So
    # `<defs>`, `<symbol>`, `<clipPath>`, `<mask>`, `<pattern>` and `<marker>`, which hold
    # geometry not drawn where it is defined, are excluded by absence, and a new template element
    # is excluded the day it is invented. The opposite failure, a real container missing here,
    # renders as absent, which is visible rather than silent.
    CONTAINERS = %w[svg g a switch].freeze

    # CSS absolute units in millimetres. `px` is 1/96 in by definition in CSS/SVG, not a screen
    # pixel, which is what makes a viewBox-only SVG measurable at all.
    MM_PER_UNIT = {
      "mm" => 1.0, "cm" => 10.0, "in" => 25.4, "pt" => 25.4 / 72, "pc" => 25.4 / 6,
      "px" => 25.4 / 96, "q" => 0.25, "" => 25.4 / 96
    }.freeze

    # An unrotated ellipse sampled at a multiple of 4 hits its axis extents exactly, so the bbox is
    # the true one (the same reason `Lbrn2::ELLIPSE_SAMPLES` is 32).
    ELLIPSE_SAMPLES = 64

    # Returns { bytes:, content_type: } — the shape GeneratePreviewJob attaches.
    def render(svg_bytes)
      Geometry.encode(build(svg_bytes))
    end

    def build(svg_bytes)
      doc = Nokogiri::XML(svg_bytes) { |c| c.recover.huge }
      root = doc.root
      # Bytes we cannot make sense of raise, so the job records `failed` instead of a ready Measure
      # view claiming "No measurable geometry" (the same contract as `Lbrn2.to_svg` and
      # `LbrnGeometry.build`). A well-formed SVG that draws nothing reaches the empty payload by
      # walking.
      raise ParseError, "not an SVG document" if root.nil? || root.name != "svg"

      sx, sy = scale(root)
      # The flatness bound for curve subdivision, converted from mm into this document's user
      # units. Half the payload tolerance, so sampling error and later thinning error together
      # stay within what `SIMPLIFY_TOLERANCE` promises.
      tolerance = (Geometry::SIMPLIFY_TOLERANCE / 2) / [ sx.abs, sy.abs, 1e-9 ].max

      counter = Counter.new
      Geometry.build(colors: ->(layers) { layers.to_h { |l| [ l, l ] } }) do |out|
        walk(root, IDENTITY, Inherited.new, tolerance, counter) do |paint, points, closed, image, curve, segments|
          out.add(layer: paint, points: points.map { |(x, y)| [ x * sx, y * sy ] },
                  closed:, image:, object_id: counter.value,
                  # At most one descriptor per contour: only a <circle>/<ellipse> yields an
                  # ellipse and only a <path> yields segments, so the `||` never chooses. A third
                  # form would have to decide its ordering here.
                  curve: (curve && Geometry.ellipse_curve(curve[0] * sx, curve[1] * sy,
                                                          curve[2] * sx.abs, curve[3] * sy.abs)) ||
                         (segments && Geometry.path_curve(scale_segments(segments, sx, sy))))
        end
      end
    end

    # The same sx/sy the points get, per axis, or the drawn curve leaves the outline `b` was
    # measured from. The axes differ under `preserveAspectRatio="none"`, so never use `sx` twice.
    # The command symbol is untouched, and `[:Z]` has no pairs.
    def scale_segments(segments, sx, sy)
      segments.map do |(cmd, *nums)|
        [ cmd, *nums.each_slice(2).flat_map { |(x, y)| [ x * sx, y * sy ] } ]
      end
    end

    ParseError = Class.new(StandardError)

    # SVG is already Y-down like the client's drawing space, so unlike DXF there is no flip, only
    # the scale. A flip added "for symmetry with Dxf" turns every SVG upside down.
    IDENTITY = [ 1.0, 0.0, 0.0, 1.0, 0.0, 0.0 ].freeze

    # `object_id` groups the contours of one element (a `d` with several subpaths is one object
    # the user clicks once). Ticks per drawn element, so ids are distinct but not dense, as in
    # `Lbrn2.each_geometry`.
    class Counter
      attr_reader :value

      def initialize = @value = 0
      def succ! = @value += 1
    end

    # Presentation state inherited down the tree. Only what this payload uses: the paint that
    # becomes a contour's layer key.
    Inherited = Struct.new(:paint) do
      def with(new_paint) = new_paint ? Inherited.new(new_paint) : self
    end

    def walk(node, xform, inherited, tolerance, counter, &block)
      node.element_children.each do |child|
        name = child.name
        world = compose(xform, parse_transform(child["transform"]))
        here = inherited.with(paint_of(child))

        if CONTAINERS.include?(name)
          walk(child, world, here, tolerance, counter, &block)
          next
        end

        contours = contours_for(child, tolerance)
        next if contours.empty?

        counter.succ!
        image = name == "image"
        curve = ellipse_curve_for(child, world)
        # One `apply` for the points and the control points alike, side by side: a control point
        # that misses the affine still yields a well-formed curve that is not the file's.
        #
        # `ellipse_curve_for`'s axis-aligned gate does not bind here, on purpose. The `"e"` form
        # has no rotation term, but a cubic transforms affinely under any matrix, so a rotated or
        # skewed <path> keeps its descriptor. Refusing it would be a downgrade with no defect.
        contours.each do |(points, closed, segments)|
          block.call(here.paint, points.map { |(x, y)| apply(world, x, y) }, closed, image, curve,
                     segments && place_segments(segments, world))
        end
      end
    end

    # Each segment's coordinate pairs through `apply`, the command symbol untouched. `[:Z]` has no
    # pairs and passes through unchanged.
    def place_segments(segments, world)
      segments.map do |(cmd, *nums)|
        [ cmd, *nums.each_slice(2).flat_map { |(x, y)| apply(world, x, y) } ]
      end
    end

    # An element -> [[points, closed], ...] in its own user units, before its transform; `path`
    # adds a third element, its cubic segment list (`SvgPath.parse`).
    #
    # Only `path` produces a descriptor. A rounded `<rect>` is built from four `A` commands through
    # the same parser and would acquire one by accident; it deliberately does not (see there).
    def contours_for(node, tolerance)
      case node.name
      when "path"     then SvgPath.parse(node["d"], tolerance)
      when "rect"     then rect_contours(node)
      when "image"    then box_contour(num(node["x"]), num(node["y"]), num(node["width"]), num(node["height"]))
      when "circle"   then ellipse_contours(num(node["cx"]), num(node["cy"]), num(node["r"]), num(node["r"]))
      when "ellipse"  then ellipse_contours(num(node["cx"]), num(node["cy"]), num(node["rx"]), num(node["ry"]))
      when "line"     then line_contours(node)
      when "polyline" then points_contours(node["points"], closed: false)
      when "polygon"  then points_contours(node["points"], closed: true)
      else []
      end
    rescue SvgPath::ParseError
      # One malformed `d` must not fail the whole file; every other shape is still measurable.
      []
    end

    # Rounded corners are drawn as arcs, not approximated as square, so the outline is the one the
    # file describes.
    def rect_contours(node)
      x = num(node["x"]) || 0.0
      y = num(node["y"]) || 0.0
      w = num(node["width"])
      h = num(node["height"])
      return [] if w.nil? || h.nil? || w <= 0 || h <= 0

      rx = num(node["rx"]) || num(node["ry"]) || 0.0
      ry = num(node["ry"]) || num(node["rx"]) || 0.0
      rx = [ rx, w / 2 ].min
      ry = [ ry, h / 2 ].min
      return box_contour(x, y, w, h) if rx <= 0 || ry <= 0

      d = "M#{x + rx},#{y} H#{x + w - rx} A#{rx},#{ry} 0 0 1 #{x + w},#{y + ry} " \
          "V#{y + h - ry} A#{rx},#{ry} 0 0 1 #{x + w - rx},#{y + h} " \
          "H#{x + rx} A#{rx},#{ry} 0 0 1 #{x},#{y + h - ry} " \
          "V#{y + ry} A#{rx},#{ry} 0 0 1 #{x + rx},#{y} Z"
      # The segment list is dropped here on purpose. This `d` is synthesised by us, while every
      # other descriptor is geometry the file declared; a curve descriptor is a claim about what
      # the author drew. The decision belongs to this caller, hence `.map` rather than a flag on
      # `parse`.
      SvgPath.parse(d, Geometry::SIMPLIFY_TOLERANCE / 2).map { |(pts, closed)| [ pts, closed ] }
    end

    def box_contour(x, y, w, h)
      return [] if w.nil? || h.nil? || w <= 0 || h <= 0

      x ||= 0.0
      y ||= 0.0
      [ [ [ [ x, y ], [ x + w, y ], [ x + w, y + h ], [ x, y + h ], [ x, y ] ], true ] ]
    end

    def ellipse_contours(cx, cy, rx, ry)
      cx ||= 0.0
      cy ||= 0.0
      return [] if rx.nil? || ry.nil? || rx <= 0 || ry <= 0

      pts = (0..ELLIPSE_SAMPLES).map do |i|
        t = i * (2 * Math::PI / ELLIPSE_SAMPLES)
        [ cx + (rx * Math.cos(t)), cy + (ry * Math.sin(t)) ]
      end
      [ [ pts, true ] ]
    end

    # An axis-aligned <circle>/<ellipse> -> [cx, cy, rx, ry] in the same space as this element's
    # yielded points (post-transform, pre-viewBox-scale), or nil. `build` scales both together.
    #
    # Gated on the transform, and the refusal is the point: under a rotation or skew the `"e"`
    # form would export an upright ellipse the file does not contain, and a wrong shape is what a
    # machine cuts. Same test and reason as `Lbrn2.axis_aligned?`. Other elements are polygons or
    # flattened paths that may yield several contours, which one descriptor cannot describe.
    def ellipse_curve_for(node, world)
      return nil unless %w[circle ellipse].include?(node.name)
      return nil if world[1].abs > 1e-9 || world[2].abs > 1e-9

      rx = num(node["r"]) || num(node["rx"])
      ry = num(node["r"]) || num(node["ry"])
      return nil if rx.nil? || ry.nil? || rx <= 0 || ry <= 0

      cx, cy = apply(world, num(node["cx"]) || 0.0, num(node["cy"]) || 0.0)
      [ cx, cy, rx * world[0].abs, ry * world[3].abs ]
    end

    def line_contours(node)
      x1 = num(node["x1"]) || 0.0
      y1 = num(node["y1"]) || 0.0
      x2 = num(node["x2"]) || 0.0
      y2 = num(node["y2"]) || 0.0
      return [] if x1 == x2 && y1 == y2

      [ [ [ [ x1, y1 ], [ x2, y2 ] ], false ] ]
    end

    def points_contours(raw, closed:)
      nums = raw.to_s.scan(SvgPath::NUMBER).map(&:to_f)
      pts = nums.each_slice(2).select { |s| s.length == 2 }.map { |(x, y)| [ x, y ] }
      return [] if pts.length < 2

      pts = pts + [ pts.first ] if closed && pts.first != pts.last
      [ [ pts, closed ] ]
    end

    # ---- paint (the layer key) ----------------------------------------------------------

    # What a contour's "layer" is for an SVG: the colour it is drawn in. SVG has no layer concept
    # the format guarantees, but colour is how users already organise a laser file (LightBurn
    # assigns cut settings by stroke colour on import).
    #
    # Stroke first, then fill: a cut line is stroked, and an unstroked filled region is an engrave
    # area whose fill is its only colour. `none` falls through to the next, then to nil (black).
    def paint_of(node)
      style = inline_style(node["style"])
      %w[stroke fill].each do |prop|
        value = style[prop] || node[prop]
        next if value.nil?

        normalized = normalize_color(value)
        return normalized if normalized
      end
      nil
    end

    def inline_style(raw)
      return {} if raw.nil?

      raw.to_s.split(";").each_with_object({}) do |decl, out|
        key, value = decl.split(":", 2)
        out[key.to_s.strip.downcase] = value.strip if key && value
      end
    end

    NAMED_COLORS = {
      "black" => "#000000", "white" => "#ffffff", "red" => "#ff0000", "lime" => "#00ff00",
      "green" => "#008000", "blue" => "#0000ff", "yellow" => "#ffff00", "cyan" => "#00ffff",
      "aqua" => "#00ffff", "magenta" => "#ff00ff", "fuchsia" => "#ff00ff", "gray" => "#808080",
      "grey" => "#808080", "silver" => "#c0c0c0", "maroon" => "#800000", "olive" => "#808000",
      "navy" => "#000080", "purple" => "#800080", "teal" => "#008080", "orange" => "#ffa500"
    }.freeze

    # A colour we can hand the client as a stroke, or nil.
    #
    # Normalized rather than passed through, because the value is both the layer key and a colour
    # the client writes into an SVG attribute: `#F00`, `red` and `rgb(255,0,0)` must be one layer,
    # and an arbitrary attribute value must not pass straight through. Anything unrecognised
    # (`url(#gradient)`, `currentColor`) returns nil and draws black.
    def normalize_color(raw)
      value = raw.to_s.strip.downcase
      return nil if value.empty? || value == "none" || value == "transparent"
      return NAMED_COLORS[value] if NAMED_COLORS.key?(value)

      if (m = value.match(/\A#([0-9a-f]{3})\z/))
        return "#" + m[1].chars.map { |c| c * 2 }.join
      end
      return value if value.match?(/\A#[0-9a-f]{6}\z/)

      if (m = value.match(/\Argba?\(\s*([\d.]+)\D+([\d.]+)\D+([\d.]+)/))
        return "#" + m[1..3].map { |c| c.to_f.round.clamp(0, 255).to_s(16).rjust(2, "0") }.join
      end
      nil
    end

    # ---- units --------------------------------------------------------------------------

    # Millimetres per user unit, as [sx, sy]: the one place an SVG's numbers become physical.
    #
    #   * width/height with a viewBox: physical size over the viewBox's extent, exact.
    #   * width/height with no viewBox: user units are CSS px whatever unit the width is written
    #     in. The width only sizes the canvas; nothing maps user space onto it, so
    #     `width="100mm"` over `<rect width="80">` is an 80 px rect, as resvg draws it.
    #   * a viewBox with no usable width/height: CSS px, 96 dpi, as every browser resolves it.
    #
    # Non-uniform scales are honoured only for `preserveAspectRatio="none"`. The default `meet`
    # fits the viewBox inside the viewport preserving aspect, so the real scale is the smaller of
    # the two; per-axis would report a stretch the renderer never applies.
    def scale(root)
      vb = viewbox(root)
      w_mm = length_mm(root["width"])
      h_mm = length_mm(root["height"])

      # No viewBox: user units are px whatever the width says, which only sizes the canvas.
      return [ MM_PER_UNIT[""], MM_PER_UNIT[""] ] if vb.nil?
      return [ MM_PER_UNIT[""], MM_PER_UNIT[""] ] if w_mm.nil? && h_mm.nil?

      sx = w_mm && vb[2].positive? ? w_mm / vb[2] : nil
      sy = h_mm && vb[3].positive? ? h_mm / vb[3] : nil
      sx ||= sy
      sy ||= sx
      return [ sx, sy ] if root["preserveAspectRatio"].to_s.strip.downcase.start_with?("none")

      uniform = [ sx, sy ].min
      [ uniform, uniform ]
    end

    def viewbox(root)
      nums = root["viewBox"].to_s.scan(SvgPath::NUMBER).map(&:to_f)
      return nil unless nums.length == 4 && nums[2].positive? && nums[3].positive?

      nums
    end

    # "210mm" -> 210.0; "8.5in" -> 215.9; "500" -> px in mm; "50%" -> nil (not resolvable).
    def length_mm(raw)
      value = raw.to_s.strip.downcase
      return nil if value.empty? || value.end_with?("%")

      m = value.match(/\A(#{SvgPath::NUMBER})\s*([a-z]*)\z/o)
      return nil if m.nil?

      per = MM_PER_UNIT[m[2]]
      # `em`/`ex`/`rem` depend on a font this parser cannot see. Refusing sends `scale` to its px
      # default rather than silently treating 10em as 10px.
      return nil if per.nil?

      m[1].to_f * per
    end

    def num(raw)
      return nil if raw.nil?

      m = raw.to_s.strip.match(/\A(#{SvgPath::NUMBER})/o)
      m && m[1].to_f
    end

    # ---- transforms ---------------------------------------------------------------------

    TRANSFORM = /(matrix|translate|scale|rotate|skewX|skewY)\s*\(([^)]*)\)/

    # `transform="A B"` applies A then B to the coordinate system, so a point is mapped by
    # parent * A * B. The other order mirrors and mislocates every nested group.
    def parse_transform(raw)
      return IDENTITY if raw.nil?

      raw.to_s.scan(TRANSFORM).reduce(IDENTITY) do |acc, (op, args)|
        values = args.scan(SvgPath::NUMBER).map(&:to_f)
        compose(acc, transform_matrix(op, values))
      end
    end

    def transform_matrix(op, v)
      case op
      when "matrix"    then v.length >= 6 ? v[0, 6] : IDENTITY
      when "translate" then [ 1.0, 0.0, 0.0, 1.0, v[0] || 0.0, v[1] || 0.0 ]
      when "scale"     then [ v[0] || 1.0, 0.0, 0.0, v[1] || v[0] || 1.0, 0.0, 0.0 ]
      when "rotate"    then rotate_matrix(v)
      when "skewX"     then [ 1.0, 0.0, Math.tan((v[0] || 0.0) * Math::PI / 180), 1.0, 0.0, 0.0 ]
      when "skewY"     then [ 1.0, Math.tan((v[0] || 0.0) * Math::PI / 180), 0.0, 1.0, 0.0, 0.0 ]
      else IDENTITY
      end
    end

    # `rotate(a cx cy)` rotates about (cx, cy). Ignoring the centre rotates about the origin and
    # throws the shape across the page.
    def rotate_matrix(v)
      rad = (v[0] || 0.0) * Math::PI / 180
      cos = Math.cos(rad)
      sin = Math.sin(rad)
      r = [ cos, sin, -sin, cos, 0.0, 0.0 ]
      return r if v.length < 3

      cx = v[1]
      cy = v[2]
      compose(compose([ 1.0, 0.0, 0.0, 1.0, cx, cy ], r), [ 1.0, 0.0, 0.0, 1.0, -cx, -cy ])
    end

    # [a, b, c, d, e, f] where x' = a*x + c*y + e and y' = b*x + d*y + f.
    def compose(m1, m2)
      [ (m1[0] * m2[0]) + (m1[2] * m2[1]),
        (m1[1] * m2[0]) + (m1[3] * m2[1]),
        (m1[0] * m2[2]) + (m1[2] * m2[3]),
        (m1[1] * m2[2]) + (m1[3] * m2[3]),
        (m1[0] * m2[4]) + (m1[2] * m2[5]) + m1[4],
        (m1[1] * m2[4]) + (m1[3] * m2[5]) + m1[5] ]
    end

    def apply(m, x, y)
      [ (m[0] * x) + (m[2] * y) + m[4], (m[1] * x) + (m[3] * y) + m[5] ]
    end
  end
end
