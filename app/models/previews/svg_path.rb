require "strscan"

module Previews
  # SVG path data (`d="M 0 0 L 10 0 ..."`) → flattened polylines in the path's own user units.
  #
  # Separate from `SvgGeometry` because it is the pure-arithmetic half (no document, transforms,
  # units or colours), so the densest part of the format is testable with string literals.
  #
  # Returns one contour per subpath, each `[points, closed, segments_or_nil]`. Collapsing a `d`'s
  # subpaths (a letter with a counter, a plate with holes) into one contour would draw lines
  # joining shapes that are not joined, and measure a bbox spanning both.
  #
  # The third element is the subpath's own absolute cubic segment list:
  # `[[:M, x, y], [:L, x, y], [:C, c1x, c1y, c2x, c2y, x, y], [:Z]]` and nothing else, the
  # alphabet `Geometry.path_curve` encodes. `C` is a cubic, `S`/`T` reflect into one, `Q` converts
  # exactly, and an `A` becomes a bounded number of cubics. nil where nothing curves; see `curved`.
  module SvgPath
    module_function

    ParseError = Class.new(StandardError)

    # An SVG number: optional sign, digits with optional fraction, optional exponent.
    #
    # `.5` and `1.` are both legal, and `1.5.5` is two numbers (1.5 and .5): path data separates
    # numbers by position, not only by delimiter, so a regex demanding a separator mis-parses real
    # files. Matching greedily and continuing where each match ends handles all three.
    NUMBER = /[+-]?(?:\d*\.\d+|\d+\.?)(?:[eE][+-]?\d+)?/
    COMMAND = /[MmZzLlHhVvCcSsQqTtAa]/

    # How many arguments each command consumes per repetition: `L 1 2 3 4` is two linetos.
    ARITY = {
      "M" => 2, "L" => 2, "T" => 2, "H" => 1, "V" => 1,
      "C" => 6, "S" => 4, "Q" => 4, "A" => 7, "Z" => 0
    }.freeze

    # Deepest adaptive subdivision of one curve segment, so a degenerate control polygon cannot
    # recurse forever.
    MAX_DEPTH = 16

    # Parse `d` into [[points, closed, segments_or_nil], ...].
    #
    # `tolerance` is the flatness bound for curve subdivision, in the path's own user units. The
    # caller converts from millimetres because only it knows the scale (see `SvgGeometry`).
    def parse(data, tolerance)
      tokens = lex(data.to_s)
      return [] if tokens.empty?

      state = State.new(tolerance)
      each_command(tokens) { |cmd, args| state.apply(cmd, args) }
      state.finish
    end

    # [["M", [0.0, 0.0]], ...] — commands paired with the argument sets they were given.
    def lex(data)
      out = []
      scanner = StringScanner.new(data)
      until scanner.eos?
        scanner.skip(/[\s,]+/)
        break if scanner.eos?

        if (cmd = scanner.scan(COMMAND))
          out << [ cmd, [] ]
        elsif (num = scanner.scan(NUMBER))
          # A number before any command is malformed. Raising keeps a broken `d` from silently
          # anchoring the subpath at the origin.
          raise ParseError, "path data starts with a number" if out.empty?

          out.last.last << num.to_f
        else
          # An unknown byte cannot be resolved into a position, and guessing would misplace
          # geometry. Skip it: a file with one stray character should still measure.
          scanner.getch
        end
      end
      out
    end

    # Split each command's flat argument list into ARITY-sized sets, yielding one per set.
    #
    # A repeated `M` becomes `L`: `M 0 0 10 0 10 10` is a moveto and two linetos, not three
    # movetos (which would draw nothing). Lowercase `m` likewise continues as `l`.
    def each_command(tokens)
      tokens.each do |cmd, args|
        arity = ARITY.fetch(cmd.upcase, 0)
        if arity.zero?
          yield cmd, []
          next
        end

        sets = args.each_slice(arity).to_a
        # A trailing partial set is malformed; drop it rather than reading past the end.
        sets.pop if sets.last && sets.last.length < arity
        sets.each_with_index do |set, i|
          effective = if i.positive? && cmd == "M" then "L"
          elsif i.positive? && cmd == "m" then "l"
          else cmd
          end
          yield effective, set
        end
      end
    end

    # The pen: current point, subpath start, last control point (for S/T), the subpath's flattened
    # points and its cubic segments, and the subpaths closed so far.
    #
    # The segments are accumulated beside the points, in the same methods, on purpose: a second
    # pass reconstructing them from `d` would be a second parser free to disagree with this one.
    class State
      def initialize(tolerance)
        @tolerance = tolerance
        @subpaths = []
        @current = nil
        @segments = nil
        @start = nil
        @x = @y = 0.0
        @last_control = nil
      end

      def finish
        flush
        @subpaths
      end

      def apply(cmd, args)
        rel = cmd == cmd.downcase
        case cmd.upcase
        when "M" then move_to(*resolve(args, rel))
        when "L" then line_to(*resolve(args, rel))
        when "H" then line_to(rel ? @x + args[0] : args[0], @y)
        when "V" then line_to(@x, rel ? @y + args[0] : args[0])
        when "C" then cubic(*pairs(args, rel))
        when "S" then smooth_cubic(*pairs(args, rel))
        when "Q" then quadratic(*pairs(args, rel))
        when "T" then smooth_quadratic(*resolve(args, rel))
        when "A" then arc(args, rel)
        when "Z" then close
        end
        @last_control = nil unless %w[C S Q T].include?(cmd.upcase)
      end

      private

      # Absolute [x, y] for one coordinate pair.
      def resolve(args, rel)
        rel ? [ @x + args[0], @y + args[1] ] : [ args[0], args[1] ]
      end

      # Relative pairs are all relative to the same current point, not chained: `c` offsets both
      # control points and the endpoint from where the curve starts. Chaining bends every curve.
      def pairs(args, rel)
        args.each_slice(2).map { |(dx, dy)| rel ? [ @x + dx, @y + dy ] : [ dx, dy ] }
      end

      # The subpath the pen draws into, opened lazily. A path may begin with a drawing command and
      # no moveto; starting at the current point is what a renderer does. The descriptor's own `M`
      # is minted here too, so no implicit opener has to remember it.
      def ensure_subpath
        @current ||= [ [ @x, @y ] ]
        @start ||= [ @x, @y ]
        @segments ||= [ [ :M, @x, @y ] ]
      end

      def move_to(x, y)
        flush
        @current = [ [ x, y ] ]
        @start = [ x, y ]
        @segments = [ [ :M, x, y ] ]
        @x = x
        @y = y
      end

      def line_to(x, y)
        ensure_subpath
        @current << [ x, y ]
        # Kept even though a straight-only subpath is dropped whole: a path is continuous, and in a
        # mixed contour these are how the cubics are reached. `curved` decides at the end.
        @segments << [ :L, x, y ]
        @x = x
        @y = y
      end

      def cubic(c1, c2, to)
        ensure_subpath
        SvgPath.flatten_cubic([ @x, @y ], c1, c2, to, @tolerance, @current)
        # The same four points `flatten_cubic` samples, already absolute via `pairs`. A control
        # point resolved differently still yields a well-formed curve that is not the file's.
        @segments << [ :C, c1[0], c1[1], c2[0], c2[1], to[0], to[1] ]
        @last_control = c2
        @x, @y = to
      end

      # S: the first control point reflects the previous curve's second control point about the
      # current point; with no previous curve it is the current point (per spec).
      def smooth_cubic(c2, to)
        c1 = reflected
        cubic(c1, c2, to)
      end

      def quadratic(c, to)
        ensure_subpath
        SvgPath.flatten_quadratic([ @x, @y ], c, to, @tolerance, @current)
        @segments << SvgPath.quadratic_as_cubic([ @x, @y ], c, to)
        # The quadratic's own control point, not the converted cubic's: `T` reflects the previous
        # quadratic control point (SVG 1.1 8.3.7).
        @last_control = c
        @x, @y = to
      end

      def smooth_quadratic(x, y)
        quadratic(reflected, [ x, y ])
      end

      def reflected
        return [ @x, @y ] if @last_control.nil?

        [ (2 * @x) - @last_control[0], (2 * @y) - @last_control[1] ]
      end

      def arc(args, rel)
        rx, ry, rotation, large, sweep, x, y = args
        to = rel ? [ @x + x, @y + y ] : [ x, y ]
        ensure_subpath
        from = [ @x, @y ]
        SvgPath.flatten_arc(from, rx, ry, rotation, large, sweep, to, @tolerance, @current)
        @segments.concat(SvgPath.arc_cubics(from, rx, ry, rotation, large, sweep, to, @tolerance))
        @x, @y = to
      end

      def close
        return if @current.nil?

        # A closed subpath repeats its start as its last point, matching Lbrn2 and Dxf.
        # `Geometry.simplify` keeps first and last, so the contour still closes after thinning.
        @current << @start.dup if @current.last != @start
        # The `Z` makes the drawn <path> a closed subpath, so it is fillable and hit-testable.
        @segments << [ :Z ]
        @subpaths << [ @current, true, SvgPath.curved(@segments) ]
        @current = nil
        @segments = nil
        @x, @y = @start
        # `Z` returns the pen to the subpath start, and a following drawing command begins a new
        # subpath there without a moveto. Dropping @start would anchor it at the origin.
      end

      def flush
        return if @current.nil?

        @subpaths << [ @current, false, SvgPath.curved(@segments) ] if @current.length >= 2
        @current = nil
        @segments = nil
      end
    end

    # ---- the segment list -----------------------------------------------------------------

    # A subpath's segments, or nil when nothing in it curves: a decision. A run of `L` ops is
    # already described exactly by the points, so a descriptor would restate it on every contour.
    # A contour mixing straight and curved commands keeps all its segments.
    #
    # `Lbrn2.curved_segments` makes the same decision on the other producer leg; each is one
    # `any?` over a list only that traversal holds. If a third producer arrives, fold them into
    # `Geometry.path_curve` instead of adding a copy.
    def curved(segments)
      segments&.any? { |(cmd, *)| cmd == :C } ? segments : nil
    end

    # A quadratic is a cubic exactly (degree elevation): c1 = p0 + ⅔(c − p0), c2 = p + ⅔(c − p).
    #
    # Do not use the quadratic's own control point for both cubic controls: that looks right
    # (right endpoints, right tangents) but misses by a third of the bulge (`svg_path_test.rb`).
    def quadratic_as_cubic(p0, c, to)
      [ :C,
        p0[0] + (2.0 / 3.0 * (c[0] - p0[0])), p0[1] + (2.0 / 3.0 * (c[1] - p0[1])),
        to[0] + (2.0 / 3.0 * (c[0] - to[0])), to[1] + (2.0 / 3.0 * (c[1] - to[1])),
        to[0], to[1] ]
    end

    # ---- curve flattening ---------------------------------------------------------------

    # Adaptive by flatness, never a fixed sample count. A fixed count undersamples a large curve,
    # and an undersampled chord sits inside the true curve, so its bbox and diameter read small,
    # silently. Subdividing until the control polygon is within `tolerance` bounds the error in the
    # payload's own units whatever the curve's size.
    #
    # Appends to `out` and does not append the start point, which the caller already has; doing so
    # would duplicate every segment join.
    def flatten_cubic(p0, p1, p2, p3, tolerance, out, depth = 0)
      if depth >= MAX_DEPTH || cubic_flat?(p0, p1, p2, p3, tolerance)
        out << p3
        return
      end

      p01 = mid(p0, p1); p12 = mid(p1, p2); p23 = mid(p2, p3)
      p012 = mid(p01, p12); p123 = mid(p12, p23)
      mid_point = mid(p012, p123)
      flatten_cubic(p0, p01, p012, mid_point, tolerance, out, depth + 1)
      flatten_cubic(mid_point, p123, p23, p3, tolerance, out, depth + 1)
    end

    def flatten_quadratic(p0, p1, p2, tolerance, out, depth = 0)
      if depth >= MAX_DEPTH || Geometry.point_segment_distance(p1, p0, p2) <= tolerance
        out << p2
        return
      end

      p01 = mid(p0, p1); p12 = mid(p1, p2)
      mid_point = mid(p01, p12)
      flatten_quadratic(p0, p01, mid_point, tolerance, out, depth + 1)
      flatten_quadratic(mid_point, p12, p2, tolerance, out, depth + 1)
    end

    # Flat when both control points lie within `tolerance` of the chord. Checking one lets an
    # S-shaped segment, with controls on opposite sides, pass as flat.
    def cubic_flat?(p0, p1, p2, p3, tolerance)
      Geometry.point_segment_distance(p1, p0, p3) <= tolerance &&
        Geometry.point_segment_distance(p2, p0, p3) <= tolerance
    end

    def mid(a, b) = [ (a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0 ]

    # SVG's ENDPOINT arc parameterization → centre parameterization → sampled points.
    def flatten_arc(from, rx, ry, rotation_deg, large, sweep, to, tolerance, out)
      params = arc_params(from, rx, ry, rotation_deg, large, sweep, to)
      if params.nil?
        out << to
        return
      end

      cx, cy, rx, ry, phi, theta1, delta = params
      steps = arc_steps([ rx, ry ].max, delta.abs, tolerance)
      (1..steps).each { |i| out << arc_point(cx, cy, rx, ry, phi, theta1 + (delta * i / steps)) }
    end

    # SVG's endpoint parameterization -> the centre one, as [cx, cy, rx, ry, phi, theta1, delta],
    # or nil where the arc degenerates to a line. SVG 1.1 appendix F.6.5/F.6.6, including its
    # corrections: a zero radius is a line, and radii too small to span the endpoints scale up.
    #
    # One definition, read by both `flatten_arc` and `arc_cubics`. A second copy would let the
    # measured points and the drawn cubics disagree, a picture contradicting the readout.
    def arc_params(from, rx, ry, rotation_deg, large, sweep, to)
      rx = rx.abs
      ry = ry.abs
      return nil if rx.zero? || ry.zero? || (from[0] == to[0] && from[1] == to[1])

      phi = rotation_deg * Math::PI / 180
      cos_phi = Math.cos(phi)
      sin_phi = Math.sin(phi)

      dx2 = (from[0] - to[0]) / 2.0
      dy2 = (from[1] - to[1]) / 2.0
      x1p = (cos_phi * dx2) + (sin_phi * dy2)
      y1p = (-sin_phi * dx2) + (cos_phi * dy2)

      # F.6.6.2 — grow radii that cannot reach across the chord.
      lambda_ = ((x1p * x1p) / (rx * rx)) + ((y1p * y1p) / (ry * ry))
      if lambda_ > 1
        scale = Math.sqrt(lambda_)
        rx *= scale
        ry *= scale
      end

      num = (rx * rx * ry * ry) - (rx * rx * y1p * y1p) - (ry * ry * x1p * x1p)
      den = (rx * rx * y1p * y1p) + (ry * ry * x1p * x1p)
      factor = den.zero? ? 0.0 : Math.sqrt([ num / den, 0.0 ].max)
      # F.6.5.2: the sign is + when the two flags differ and - when they agree. Two named booleans
      # rather than `large != 0 == (sweep != 0)`, which leans on comparison chaining.
      large_flag = !large.to_i.zero?
      sweep_flag = !sweep.to_i.zero?
      factor = -factor if large_flag == sweep_flag

      cxp = factor * rx * y1p / ry
      cyp = -factor * ry * x1p / rx
      cx = (cos_phi * cxp) - (sin_phi * cyp) + ((from[0] + to[0]) / 2.0)
      cy = (sin_phi * cxp) + (cos_phi * cyp) + ((from[1] + to[1]) / 2.0)

      theta1 = angle(1.0, 0.0, (x1p - cxp) / rx, (y1p - cyp) / ry)
      delta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
      delta %= 2 * Math::PI
      if sweep.to_i.zero?
        delta -= 2 * Math::PI if delta.positive?
      elsif delta.negative?
        delta += 2 * Math::PI
      end

      [ cx, cy, rx, ry, phi, theta1, delta ]
    end

    # A point on the centre-parameterised ellipse at angle `t`.
    def arc_point(cx, cy, rx, ry, phi, t)
      cos_phi = Math.cos(phi)
      sin_phi = Math.sin(phi)
      [ (cos_phi * rx * Math.cos(t)) - (sin_phi * ry * Math.sin(t)) + cx,
        (sin_phi * rx * Math.cos(t)) + (cos_phi * ry * Math.sin(t)) + cy ]
    end

    # d/dt of `arc_point` — the ellipse's tangent vector, which is what the cubic fit below
    # scales to place its control points.
    def arc_tangent(rx, ry, phi, t)
      cos_phi = Math.cos(phi)
      sin_phi = Math.sin(phi)
      [ (-cos_phi * rx * Math.sin(t)) - (sin_phi * ry * Math.cos(t)),
        (-sin_phi * rx * Math.sin(t)) + (cos_phi * ry * Math.cos(t)) ]
    end

    # An `A` command as cubics, because the wire form has no arc:
    #
    #   * An SVG arc under a non-uniform scale is a different ellipse arc, needing a rotation term
    #     neither the `"e"` nor the `"a"` form carries. A cubic transforms affinely under any
    #     matrix, so a rotated or skewed `<path>` keeps its descriptor (`SvgGeometry.walk`).
    #   * Endpoint parameterisation is ill-conditioned under rounding (see `Geometry.arc_curve`);
    #     rounding a cubic's points moves the curve by at most the rounding step, at any radius.
    #
    # A degenerate arc becomes an `L`, matching `flatten_arc`; a subpath of only degenerate arcs
    # then holds no `:C`, and `curved` drops it.
    def arc_cubics(from, rx, ry, rotation_deg, large, sweep, to, tolerance)
      params = arc_params(from, rx, ry, rotation_deg, large, sweep, to)
      return [ [ :L, to[0], to[1] ] ] if params.nil?

      cx, cy, rx, ry, phi, theta1, delta = params
      n = arc_cubic_steps([ rx, ry ].max, delta.abs, tolerance)
      step = delta / n
      # The tangent-scaling constant for a sub-arc of `step` radians: the cubic matching position
      # and tangent at both ends. Its residual error is what `cubic_arc_error` bounds.
      alpha = 4.0 / 3.0 * Math.tan(step / 4.0)
      (0...n).map do |i|
        t0 = theta1 + (step * i)
        t1 = t0 + step
        p0 = arc_point(cx, cy, rx, ry, phi, t0)
        p1 = arc_point(cx, cy, rx, ry, phi, t1)
        d0 = arc_tangent(rx, ry, phi, t0)
        d1 = arc_tangent(rx, ry, phi, t1)
        [ :C,
          p0[0] + (alpha * d0[0]), p0[1] + (alpha * d0[1]),
          p1[0] - (alpha * d1[0]), p1[1] - (alpha * d1[1]),
          p1[0], p1[1] ]
      end
    end

    # The π/2 floor makes a circle four cubics; 32 stops a pathological radius generating
    # thousands of segments on a payload with a size budget.
    MAX_ARC_CUBICS = 32

    # Cubics per arc, bounded by geometric error rather than a fixed count (measure-view.md).
    #
    # Four per full turn is the floor, not the answer: the fit's radial error is 2.7e-4·r at π/2,
    # over 0.05 mm at r = 200, worse than the points it rides beside. A descriptor less faithful
    # than the polyline it replaces is a defect, so the count grows with the radius.
    def arc_cubic_steps(radius, radians, tolerance)
      n = (radians / (Math::PI / 2)).ceil.clamp(1, 4)
      n += 1 while n < MAX_ARC_CUBICS && cubic_arc_error(radius, radians / n) > tolerance
      n
    end

    # The maximum radial deviation of one tangent-matched cubic from the arc it approximates:
    # r·(2/27)·sin⁶(θ/4)/cos²(θ/4). 2.7e-4·r at θ = π/2, and it falls as roughly θ⁶, which is why
    # one extra split buys an order of magnitude.
    def cubic_arc_error(radius, theta)
      cos = Math.cos(theta / 4.0).abs
      return Float::INFINITY if cos < 1e-9

      radius * (2.0 / 27.0) * (Math.sin(theta / 4.0)**6) / (cos * cos)
    end

    # Signed angle between two vectors, as F.6.5.4 defines it.
    def angle(ux, uy, vx, vy)
      dot = (ux * vx) + (uy * vy)
      len = Math.sqrt(((ux * ux) + (uy * uy)) * ((vx * vx) + (vy * vy)))
      return 0.0 if len.zero?

      a = Math.acos((dot / len).clamp(-1.0, 1.0))
      ((ux * vy) - (uy * vx)).negative? ? -a : a
    end

    # Segments needed so an arc of `radius` spanning `radians` stays within `tolerance` of its
    # chords: sagitta = r(1 - cos(θ/2n)). Same bound as `Dxf.arc_samples`, but absolute, because
    # this parser knows its scale (the caller converts the mm tolerance) and the DXF traversal
    # deliberately does not.
    def arc_steps(radius, radians, tolerance)
      return 1 if radius <= 0 || radians <= 0

      ratio = (tolerance / radius).clamp(1e-9, 0.5)
      (radians / (2 * Math.acos(1 - ratio))).ceil.clamp(1, 512)
    end
  end
end
