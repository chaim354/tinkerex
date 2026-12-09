module Previews
  # DXF (`.dxf`) → SVG → PNG, and → the Measure view's geometry payload.
  #
  # DXF is a tagged "group code / value" ASCII format: an integer group code on one line, its value
  # on the next. DWG (the binary sibling) has no permissive parser (LibreDWG is GPL) and is not
  # handled. A minimal, dependency-free Ruby parser reads the common 2D entities of a laser/CNC
  # source (LINE, LWPOLYLINE/POLYLINE, CIRCLE, ARC, SPLINE, and BLOCK bodies placed by their
  # INSERTs), emits an SVG, and rasterises it through `Svg`. A type not on that list is reported
  # rather than dropped; see `flatten` and `Geometry.build`'s `unreadable:`. Pure stdlib, so no
  # GPL/AGPL dependency and no Python runtime.
  #
  # One traversal, two artifacts (`each_geometry`): the thumbnail and the Measure payload read the
  # same walk, so a file cannot render one way and measure another (§14h). `Lbrn2.each_geometry`
  # has the same shape for the same reason.
  #
  # `available?` gates the thumbnail only; measuring needs no rasterizer (see `render`).
  module Dxf
    module_function

    ParseError = Class.new(StandardError)

    EXTENSIONS = %w[dxf].freeze

    STROKE = "#000000".freeze

    def available? = Previews::Svg.available?

    # The Measure payload needs no rasterizer: parsing group-code pairs is pure Ruby. See
    # `Previews::Registry.available_for?`.
    def available_for?(kind) = kind == "geometry" || available?

    # Which build produced a stored artifact; see `Enqueue.revision_for`. Per kind, so bumping the
    # measure payload does not re-render every DXF thumbnail. `each_geometry` feeds both artifacts,
    # so a change there moves `DxfGeometry::FORMAT_REVISION` too.
    #
    #   1  original (thumbnail)
    #   2  SPLINE drawn, POLYLINE bulges drawn as arcs, BLOCK bodies placed at their INSERTs, and a
    #      full-turn ARC drawn as a circle. One bump for several changes: a revision names a build,
    #      not a reason.
    #   3  a degree-3 SPLINE draws as its own cubics (`path_svg`)
    #   4  the row stores the drawing's size in mm (Previews::Dimensions), measured in the same walk
    #      that draws it. The picture's bytes do not move.
    THUMBNAIL_REVISION = 4

    def payload_revision(kind)
      kind == "geometry" ? Previews::DxfGeometry::PAYLOAD_REVISION : THUMBNAIL_REVISION
    end

    # `kind` selects the artifact. The geometry arm runs even where `available?` is false: the
    # measure payload is JSON from parsed numbers and needs no resvg (`available_for?`).
    def render(dxf_bytes, size: 512, kind: "thumbnail")
      return Previews::DxfGeometry.render(dxf_bytes) if kind == "geometry"

      svg, drawn = drawing(dxf_bytes, size:)
      Previews::Svg.rasterize(svg, size:)
                          .merge(metadata: Previews::Dimensions.job_metadata(drawn))
    end

    # ---- the one traversal -------------------------------------------------------------

    # Takes the tokenized pairs, not the raw bytes, like `Lbrn2.each_geometry` takes the parsed
    # document: both artifacts already need the pairs, and the lex is the expensive half, so a
    # traversal lexing for itself would lex every file twice. `dxf_geometry_test.rb` guards this by
    # counting `tokenize` calls, since lexing twice draws the identical picture.
    #
    # Yields every drawable entity as
    #   (layer_name, [[x, y], ...], closed?, curve_or_nil, object_id)
    # with points in DXF model space: native drawing units, Y-up. Inside a BLOCK they are the
    # definition coordinates carried through the INSERT's affine, the only transform applied here.
    # Neither the Y-flip nor the unit scale is applied: the thumbnail wants a flip and no scale,
    # the payload wants both, and pre-applying either would force one consumer to undo it.
    #
    # `curve` is a richer rendering of the same points, never a substitute (as in
    # `Lbrn2.each_geometry`). CIRCLE and ARC are exact primitives and a degree-3 SPLINE decomposes
    # into exact cubics, so the thumbnail stays crisp, while a measuring caller reads the points
    # and is correct ignoring `curve`. Using `curve` instead of the points would read different
    # geometry from the one the bbox was computed from.
    #
    # `object_id` counts yielded entities in document order from 1. An entity that yields nothing
    # consumes no id here (unlike `Lbrn2`'s counter). Rely on equality only.
    #
    # `unreadable:` is an optional tally the caller owns (`{ "ELLIPSE" => 2 }`), filled with what
    # this walk met and could not draw, so the payload can say so (see `Geometry.build`). Two
    # fillers that are not interchangeable: `parse_document` counts a type this parser does not
    # handle at all, and `tally_refusal` counts a handled type meeting an instance it cannot read.
    # Handed in rather than returned because `Geometry.build` binds its `unreadable:` before the
    # block runs. The thumbnail passes none; which entities draw is identical either way.
    #
    # A BLOCK is placed by its INSERTs and drawn nowhere else (see `parse_document`), so the walk is
    # recursive: an INSERT expands its block's entities under a composed affine.
    def each_geometry(pairs, unreadable: nil, &block)
      entities, blocks = parse_document(pairs, unreadable:)
      state = { off: layers_off(pairs), blocks:, unreadable:, counter: 0 }

      emit_entities(entities, IDENTITY, state, [].freeze, &block)
    end

    # One level of the walk: a list of entity records under one accumulated transform.
    #
    # `state` carries the object-id counter because the recursion must share it: a block placed
    # twice yields two independently selectable shapes, and a per-level counter would give both
    # copies the same id.
    def emit_entities(entities, xf, state, stack, &block)
      entities.each do |entity|
        layer = entity[:codes][8].first
        # A layer switched off (a negative colour on its table entry) is honoured, as in
        # `Lbrn2.hidden_cuts`: it is construction geometry the author chose not to cut, and
        # drawing it would also fold it into the measured extent.
        #
        # Checked before the INSERT branch, so an INSERT on an off layer hides its whole block.
        next if layer && state[:off].include?(layer)

        if entity[:type] == "INSERT"
          emit_insert(entity, xf, state, stack, &block)
          next
        end

        points, closed, curve = flatten(entity, state[:unreadable])
        if points.nil? || points.length < 2
          tally_refusal(entity, state[:unreadable])
          next
        end

        tally_lwpolyline_bulge(entity, state[:unreadable])

        state[:counter] += 1
        block.call(layer, apply_affine(points, xf), closed, transform_curve(curve, xf), state[:counter])
      end
    end

    # ---- blocks and inserts --------------------------------------------------------------

    # An INSERT places a block's entities under a composed affine.
    #
    # Every path that declines to place a block tallies, which is why there are four named
    # refusals rather than a `return`. INSERT is in `ENTITY_TYPES`, so `parse_document`'s
    # type-based tally never fires for it, and an INSERT never reaches `flatten`, so
    # `tally_refusal` cannot cover it either. Without these, a refused insert would vanish while
    # the status line said nothing was skipped.
    #
    # Distinct names, not a bare `INSERT`: an undefined block, nesting deeper than we follow and a
    # self-containing block are different claims and must not add up into one number.
    # `INSERT(unknown-block)` is the likely real one: a file saved without its dependencies, or a
    # BLOCKS section this parser declined to read (`parse_document` requires the section label).
    UNKNOWN_BLOCK = "INSERT(unknown-block)".freeze
    CYCLIC_BLOCK = "INSERT(cyclic)".freeze
    TOO_DEEP_BLOCK = "INSERT(too-deep)".freeze
    TOO_MANY_CELLS = "INSERT(too-many)".freeze

    # How far a chain of nested INSERTs is followed. Not the cycle guard (the stack below refuses a
    # self-containing block): this bounds the other explosion, a block inserting two children each
    # inserting two more, which doubles drawn geometry per level from a linearly growing file. Real
    # nesting is shallow, so 16 is far outside anything a drawing does.
    MAX_INSERT_DEPTH = 16

    # A MINSERT's row x column counts come from the file, the one place a tiny input can demand
    # unbounded output (twelve bytes can ask for billions of copies). A renderer reading user files
    # must not be hangable by one. The ceiling is where an honest drawing could plausibly reach
    # (a 100 x 100 perforation grid).
    MAX_INSERT_CELLS = 10_000

    # `stack` is the recursion path (the chain of blocks being expanded), not a global visited set.
    # A set is the obvious spelling and a data-loss bug: a block placed twice is ordinary, and a set
    # would draw the first placement and silently drop the rest. A path answers "does this block
    # contain itself", per branch: `stack + [name]` is a new array, so a sibling INSERT of the same
    # block still expands.
    def emit_insert(entity, outer, state, stack, &block)
      c = entity[:codes]
      name = c[2].first
      body = name && state[:blocks][name]

      return tally_insert(state, UNKNOWN_BLOCK) if body.nil?
      return tally_insert(state, CYCLIC_BLOCK) if stack.include?(name)
      return tally_insert(state, TOO_DEEP_BLOCK) if stack.length >= MAX_INSERT_DEPTH

      cols = array_count(c[70])
      rows = array_count(c[71])
      return tally_insert(state, TOO_MANY_CELLS) if cols * rows > MAX_INSERT_CELLS

      inner_stack = stack + [ name ]
      rows.times do |row|
        cols.times do |col|
          xf = compose(outer, insert_affine(c, body[:base], col, row))
          emit_entities(body[:entities], xf, state, inner_stack, &block)
        end
      end
    end

    def tally_insert(state, key)
      unreadable = state[:unreadable]
      unreadable[key] = (unreadable[key] || 0) + 1 if unreadable
      nil
    end

    # A MINSERT count, defaulting to one. `70`/`71` are absent on an ordinary INSERT, and some
    # exporters write 0 for "not an array"; both mean one placement, never "draw nothing".
    def array_count(list)
      n = f1(list)
      n.nil? || n < 1 ? 1 : n.to_i
    end

    # One array cell's affine, as [a, b, c, d, e, f] meaning x' = ax + by + e, y' = cx + dy + f.
    #
    # Scale, then rotate, then translate: the format's order. The other order is also a plausible
    # drawing, which is why the fixture pins it.
    #
    # The block's base point is subtracted first: it is the block's origin, and its entity
    # coordinates are relative to it. Folded into the translation (`t - L·base`) so one affine
    # describes the placement and composes with its parent's by multiplication.
    #
    # A negative scale is a mirror and keeps its sign. Reading `|sx|` draws the block on the wrong
    # side of the insertion point with a bbox of identical width.
    #
    # The array step rides the rotated axes: `44`/`45` are spacings along the block's own X and Y.
    def insert_affine(codes, base, col, row)
      sx = insert_scale(codes[41])
      sy = insert_scale(codes[42])
      rot = (f1(codes[50]) || 0.0) * Math::PI / 180
      cos = Math.cos(rot)
      sin = Math.sin(rot)

      a = cos * sx
      b = -sin * sy
      c = sin * sx
      d = cos * sy

      dx = col * (f1(codes[44]) || 0.0)
      dy = row * (f1(codes[45]) || 0.0)
      tx = (f1(codes[10]) || 0.0) + (cos * dx) - (sin * dy)
      ty = (f1(codes[20]) || 0.0) + (sin * dx) + (cos * dy)

      bx, by = base
      [ a, b, c, d, tx - (a * bx) - (b * by), ty - (c * bx) - (d * by) ]
    end

    # An absent scale is 1, the format's default. A stated scale is honoured verbatim, zero
    # included: substituting 1 would draw a full-size copy the file never asked for.
    def insert_scale(list)
      s = f1(list)
      s.nil? ? 1.0 : s
    end

    # The transform a top-level entity carries, compared by identity, not value. `apply_affine` and
    # `compose` short-circuit on `equal?(IDENTITY)`, so an entity outside any block keeps the very
    # Floats `flatten` produced: no multiply by 1.0, no `-0.0`, no rounding. A file with no BLOCKS
    # section renders byte-identical, which the two fixture digests assert.
    IDENTITY = [ 1.0, 0.0, 0.0, 1.0, 0.0, 0.0 ].freeze

    def apply_affine(points, xf)
      return points if xf.equal?(IDENTITY)

      a, b, c, d, e, f = xf
      points.map { |(x, y)| [ (a * x) + (b * y) + e, (c * x) + (d * y) + f ] }
    end

    # The same affine `apply_affine` gives the points, applied to a path descriptor's control
    # points, directly beneath it so a change to one and not the other is visible. A control point
    # that misses the placement yields a well-formed wrong curve, and the thumbnail draws the
    # descriptor instead of the points, so nothing goes red. The command symbol is untouched, and
    # `[:Z]` has no pairs.
    def place_segments(segments, xf)
      a, b, c, d, e, f = xf
      segments.map do |(cmd, *nums)|
        [ cmd, *nums.each_slice(2).flat_map { |(x, y)| [ (a * x) + (b * y) + e, (c * x) + (d * y) + f ] } ]
      end
    end

    # outer ∘ inner: the parent's placement applied to the child's, as a nested INSERT needs.
    # "Add the translations" goes wrong as soon as the parent rotates.
    def compose(outer, inner)
      return inner if outer.equal?(IDENTITY)

      oa, ob, oc, od, oe, of = outer
      ia, ib, ic, id, ie, if_ = inner
      [ (oa * ia) + (ob * ic), (oa * ib) + (ob * id),
        (oc * ia) + (od * ic), (oc * ib) + (od * id),
        (oa * ie) + (ob * if_) + oe, (oc * ie) + (od * if_) + of ]
    end

    # A placed curve descriptor: transformed when it survives the transform, dropped when it does
    # not, never left in the block's own coordinates. `curve` must move with its points, and the
    # thumbnail draws the descriptor instead of the points, so a stale one is a wrong picture.
    #
    # Only a similarity keeps a circle a circle. Under a non-uniform scale a circle becomes a
    # rotated ellipse, which the `e`/`a` forms cannot express, so no descriptor is emitted.
    # Dropping is always safe: the points carry the true shape and the measurements. The `:path`
    # arm is the exception and answers first, because a cubic survives any affine (§14h).
    #
    # A mirror reverses an arc's direction, so the endpoints swap: DXF arcs sweep counter-clockwise
    # from a0 to a1, and a negative determinant flips that. Leaving a0 alone draws the
    # complementary arc. `sweep` is carried across unchanged: a similarity preserves it, and
    # recomputing would turn `arc_points`' deliberate 360 back into 0.
    SIMILARITY_EPSILON = 1e-9

    def transform_curve(curve, xf)
      return nil if curve.nil?
      return curve if xf.equal?(IDENTITY)
      # A cubic path never drops; do not "fix" this into a refusal by analogy with the similarity
      # test below. An `e` or `a` names a circle, which only a similarity preserves. A cubic is a
      # convex combination of its control points, so any affine (non-uniform scale, shear,
      # mirror) maps it exactly by mapping those points. Refusing would coarsen every spline
      # placed through a BLOCK.
      return curve.merge(segments: place_segments(curve[:segments], xf)) if curve[:type] == :path

      a, b, c, d = xf
      scale = Math.sqrt((a * a) + (c * c))
      return nil unless scale.positive?

      tol = SIMILARITY_EPSILON * scale * scale
      return nil unless ((b * b) + (d * d) - (scale * scale)).abs <= tol
      return nil unless ((a * b) + (c * d)).abs <= tol

      placed = curve.merge(cx: (a * curve[:cx]) + (b * curve[:cy]) + xf[4],
                           cy: (c * curve[:cx]) + (d * curve[:cy]) + xf[5],
                           r: curve[:r] * scale)
      return placed if curve[:type] == :circle

      a0 = placed_angle(curve[:a0], xf)
      a1 = placed_angle(curve[:a1], xf)
      a0, a1 = a1, a0 if ((a * d) - (b * c)).negative?
      placed.merge(a0:, a1:)
    end

    # Where the transform sends the direction the angle names, read off the image of the unit
    # vector, so one expression covers a rotation, a mirror and both at once.
    def placed_angle(degrees, xf)
      a, b, c, d = xf
      t = degrees * Math::PI / 180
      vx = Math.cos(t)
      vy = Math.sin(t)
      (Math.atan2((c * vx) + (d * vy), (a * vx) + (b * vy)) * 180 / Math::PI) % 360
    end

    # A drawable type this parser met and refused, counted separately from one it cannot draw at
    # all.
    #
    # `parse_document`'s tally is type-based and stops firing the moment a type joins
    # `ENTITY_TYPES`, so instances `flatten` refuses would vanish while the status line said
    # nothing was skipped. The same trap waits for every type promoted into `ENTITY_TYPES`.
    #
    # A distinct name, never the bare type: "cannot read this type" and "read this one and it was
    # broken" are different claims and must not add up into one number.
    #
    # Only the types listed, deliberately. A LINE with one endpoint, a zero-radius CIRCLE or a
    # one-vertex POLYLINE has no extent, so the drawing and bbox are complete without it and a
    # report would be noise. A refused SPLINE loses a real curve.
    REFUSAL_TALLIED = %w[SPLINE].to_set.freeze
    REFUSAL_SUFFIX = "(malformed)".freeze

    def tally_refusal(entity, unreadable)
      return unless unreadable && REFUSAL_TALLIED.include?(entity[:type])

      key = entity[:type] + REFUSAL_SUFFIX
      unreadable[key] = (unreadable[key] || 0) + 1
    end

    # An LWPOLYLINE's bulges are counted, not drawn (see `bulge_arc` for why only POLYLINE's are),
    # and the shortfall must be said explicitly: LWPOLYLINE is in `ENTITY_TYPES`, so the
    # type-based tally never sees a bulged one, which reaches `add` chorded. A distinct name,
    # never a bare `LWPOLYLINE`.
    #
    # One per entity, not per bulge, so the count means what every other entry means: contours we
    # did not fully read. Called after the flatten guard (only shapes that drew) and after the
    # off-layer skip (a hidden layer is neither drawn, measured, nor complained about).
    #
    # The type check matters: code 42 is not "bulge" but whatever each record type means by 42
    # (a SPLINE's tolerance, fields on VPORT and STYLE records). Looking for the code alone would
    # report bulges in files that have none.
    LWPOLYLINE_BULGE = "LWPOLYLINE(bulge)".freeze

    def tally_lwpolyline_bulge(entity, unreadable)
      return unless unreadable && entity[:type] == "LWPOLYLINE" && entity[:codes].key?(42)
      # A zero 42 is the ordinary case (exporters write one on every straight vertex), so the
      # code's presence alone means nothing.
      return unless entity[:codes][42].any? { |v| f = Float(v, exception: false); f && !f.zero? }

      unreadable[LWPOLYLINE_BULGE] = (unreadable[LWPOLYLINE_BULGE] || 0) + 1
    end

    # An entity → [points (model space, Y-up), closed?, curve_or_nil]. nil when undrawable.
    #
    # A `case` with no `else`: a missing arm returns nil for a whole entity type, and a dropped
    # entity never reaches `Collector#add`, so it is absent from the bbox as well as the picture.
    # The `unreadable:` tally is what says so.
    #
    # A new arm here is two edits: the type must also join `ENTITY_TYPES`, which silences
    # `parse_document`'s tally for it, so refusals must then be counted by name (`tally_refusal`).
    #
    # `unreadable` reaches only the SPLINE arm, so one statement both decides and reports: a
    # rational spline draws from its points with no descriptor, and §14h requires that refusal be
    # tallied by the same reading of the weights and degree that made it, never a second reading.
    def flatten(entity, unreadable = nil)
      case entity[:type]
      when "LINE"                   then line_points(entity)
      when "CIRCLE"                 then circle_points(entity)
      when "ARC"                    then arc_points(entity)
      when "LWPOLYLINE", "POLYLINE" then polyline_points(entity)
      when "SPLINE"                 then spline_points(entity, unreadable)
      end
    end

    def line_points(entity)
      c = entity[:codes]
      x1 = f1(c[10]); y1 = f1(c[20]); x2 = f1(c[11]); y2 = f1(c[21])
      return nil if [ x1, y1, x2, y2 ].any?(&:nil?)

      [ [ [ x1, y1 ], [ x2, y2 ] ], false, nil ]
    end

    def circle_points(entity)
      c = entity[:codes]
      cx = f1(c[10]); cy = f1(c[20]); r = f1(c[40])
      return nil if [ cx, cy, r ].any?(&:nil?) || r <= 0

      n = arc_samples(r, 2 * Math::PI)
      pts = (0..n).map do |i|
        t = i * (2 * Math::PI / n)
        [ cx + (r * Math.cos(t)), cy + (r * Math.sin(t)) ]
      end
      [ pts, true, { type: :circle, cx:, cy:, r: } ]
    end

    # DXF arc angles are counter-clockwise degrees from +X, and the sweep always runs CCW from a0 to
    # a1, so a1 < a0 wraps through 360. `% 360` on the difference encodes that; a plain
    # subtraction draws the complement.
    def arc_points(entity)
      c = entity[:codes]
      cx = f1(c[10]); cy = f1(c[20]); r = f1(c[40])
      a0 = f1(c[50]); a1 = f1(c[51])
      return nil if [ cx, cy, r, a0, a1 ].any?(&:nil?) || r <= 0

      sweep = (a1 - a0) % 360
      sweep = 360.0 if sweep.zero? # a0 == a1 means the whole circle, not a zero-length arc
      rad = sweep * Math::PI / 180
      n = arc_samples(r, rad)
      start = a0 * Math::PI / 180
      pts = (0..n).map do |i|
        t = start + (i * rad / n)
        [ cx + (r * Math.cos(t)), cy + (r * Math.sin(t)) ]
      end
      [ pts, false, { type: :arc, cx:, cy:, r:, a0:, a1:, sweep: } ]
    end

    # LWPOLYLINE: vertex X in code 10 (repeated), Y in code 20 (repeated). Old-style POLYLINE
    # carries its verts as following VERTEX entities, reclaimed by fold_polyline_vertices, which is
    # also where a bulge survives, as an optional third element per vertex.
    #
    # No curve descriptor, though a bulged segment is an exact arc: `g` is per contour, and a
    # polyline is one contour of many segments (a slot is two lines and two semicircles). One arc's
    # descriptor would claim the whole contour is that arc. A per-segment descriptor would be a
    # wire-format change.
    def polyline_points(entity)
      c = entity[:codes]
      raw =
        if entity[:verts]&.any?
          entity[:verts].map do |(x, y, bulge)|
            [ Float(x, exception: false), Float(y, exception: false),
              bulge && Float(bulge, exception: false) ]
          end
        else
          xs = c[10].map { |v| Float(v, exception: false) }
          ys = c[20].map { |v| Float(v, exception: false) }
          xs.zip(ys)
        end
      pts = raw.reject { |(x, y)| x.nil? || y.nil? }
      return nil if pts.length < 2

      closed = (c[70].first.to_i & 1) == 1
      [ expand_bulges(pts, closed), closed, nil ]
    end

    # Vertices (each optionally carrying a bulge) -> the flattened contour.
    #
    # Vertices (each optionally carrying a bulge) -> the flattened contour.
    #
    # A closed polyline repeats its first point as its last, matching `Lbrn2`'s Rect/Ellipse.
    # `Geometry.simplify` keeps first and last, so it still closes after thinning; omitting it
    # leaves closed contours a point short of their outline.
    #
    # The closing segment can carry a bulge: one on the last vertex of a closed polyline describes
    # last -> first, which a walk over consecutive pairs never visits. Missing it turns a slot
    # (two straight sides, two semicircular ends) into a plausible D-shape of half the height.
    #
    # The "already closed" test compares coordinates only: an exporter's explicit repeat of the
    # first vertex carries its own bulge, and comparing whole records would append a zero-length
    # closing segment.
    def expand_bulges(pts, closed)
      segments = pts.each_cons(2).to_a
      segments << [ pts.last, pts.first ] if closed && pts.first[0, 2] != pts.last[0, 2]

      out = [ pts.first[0, 2] ]
      segments.each { |(from, to)| out.concat(bulge_arc(from, to) || [ to[0, 2] ]) }
      out
    end

    # One bulged segment -> its arc's points, excluding the start (the caller holds it). nil when
    # the segment is straight, the caller's signal to keep the chord.
    #
    # A bulge is an arc recorded on a vertex. Reading only the coordinates draws its chord, whose
    # bbox is too small (an outward arc reaches past the chord), so the job size would describe a
    # subset of the part.
    #
    # Only POLYLINE reaches here. A `VERTEX` is its own record, so `codes[42]` is unambiguously its
    # bulge. An LWPOLYLINE holds an optional 42 per vertex inline, and `parse_document` groups
    # values by code, so which 42 belongs to which vertex is lost before anything can read it.
    # That half is reported (`tally_lwpolyline_bulge`) rather than guessed at.
    #
    # The maths: `b = tan(Δθ/4)` with Δθ the signed included angle, positive counter-clockwise, so
    # Δθ = 4·atan(b) and |Δθ| < 2π. For chord length c the signed radius is c / (2·sin(Δθ/2));
    # keeping the sign places the centre on either side of the chord with one expression. The
    # centre is on the perpendicular bisector, r·cos(Δθ/2) from the midpoint along the chord
    # direction turned a quarter turn counter-clockwise. The geometric radius is |r|, and the start
    # angle is read back off the centre, since a negative r shifts the parametrisation by π.
    #
    # The sign is load-bearing and losing it is invisible: `|b|` draws the right arc on the wrong
    # side of the chord with an identically sized bbox. Only a test asserting where the box sits
    # can see it.
    #
    # `arc_samples` does the flattening, bounded by relative sagitta (the traversal does not know
    # the file's scale). Its floor of 8 costs a few points on a shallow bulge, which
    # `Geometry.simplify` removes.
    #
    # The one refusal is a radius that dwarfs its chord, covering both degenerate ends: |r|/c blows
    # up as Δθ approaches 0 or a full turn, and the points then come out of catastrophic
    # cancellation, so one bad vertex would take the file's job box with it. The fallback is the
    # chord. The threshold is far beyond any real bulge: real bulges reach about 1e5, so do not
    # tighten it into real arcs.
    MAX_BULGE_RADIUS_RATIO = 500_000.0

    def bulge_arc(from, to)
      bulge = from[2]
      return nil if bulge.nil? || bulge.zero?

      x0, y0 = from
      x1, y1 = to
      dx = x1 - x0
      dy = y1 - y0
      chord = Math.hypot(dx, dy)
      return nil if chord.zero?

      theta = 4 * Math.atan(bulge)
      half = theta / 2.0
      # Signed. A zero sin divides to Infinity rather than raising, and Infinity fails the ratio
      # test below, so there is one refusal, not two.
      r = chord / (2 * Math.sin(half))
      return nil if r.abs > chord * MAX_BULGE_RADIUS_RATIO

      offset = r * Math.cos(half) / chord
      cx = ((x0 + x1) / 2.0) - (offset * dy)
      cy = ((y0 + y1) / 2.0) + (offset * dx)

      radius = r.abs
      a0 = Math.atan2(y0 - cy, x0 - cx)
      n = arc_samples(radius, theta.abs)
      (1..n).map do |i|
        t = a0 + (i * theta / n)
        [ cx + (radius * Math.cos(t)), cy + (radius * Math.sin(t)) ]
      end
    end

    # ---- splines -----------------------------------------------------------------------

    # A SPLINE -> its flattened contour, evaluated with de Boor over the file's own knot vector.
    # nil when the record cannot be read as a curve, which `each_geometry` reports through
    # `tally_refusal`.
    #
    # Built for what real files contain: degree 3 and control-point based (no fit points). A SPLINE
    # giving fit points and no control points is refused rather than guessed at. Closed and
    # periodic flags occur in quantity, which is why this is general de Boor over the knots rather
    # than the "interior multiplicity equals the degree, so a chain of Béziers" shortcut.
    #
    # The curve descriptor is the spline's own cubics as a `"p"` path (one contour of many pieces);
    # see `spline_curve` for what is emitted and what is refused.
    def spline_points(entity, unreadable = nil)
      c = entity[:codes]
      degree = c[71].first.to_i
      cps = c[10].zip(c[20]).map { |(x, y)| [ Float(x, exception: false), Float(y, exception: false) ] }
      knots = c[40].map { |v| Float(v, exception: false) }
      return nil if degree < 1 || cps.length < degree + 1
      return nil if cps.any? { |(x, y)| x.nil? || y.nil? }
      # n + p + 1 knots for n+1 control points of degree p: the format's own arithmetic, and the
      # check that catches a truncated or padded knot run before the span search reads off its end.
      return nil if knots.length != cps.length + degree + 1 || knots.any?(&:nil?)
      # The span search and the domain assume a non-decreasing knot vector. Evaluating one that
      # is not yields a scribble whose bbox takes the whole job box with it.
      return nil unless knots.each_cons(2).all? { |(a, b)| b >= a }
      # The valid domain is [U[p], U[n+1]]; outside it the basis functions do not sum to 1 and the
      # curve is an extrapolation, not the drawing.
      return nil unless knots[cps.length] > knots[degree]

      hcp = homogeneous(cps, c[41])
      pts = flatten_spline(hcp, knots, degree)
      return nil if pts.length < 2

      # Flag bit 0 is closed. The first point is repeated as the last, as in `polyline_points`,
      # so the outline stays closed after thinning.
      closed = (c[70].first.to_i & 1) == 1
      pts << pts.first.dup if closed && pts.first != pts.last
      # After the refusals above, so one entity makes at most one claim: a dropped spline is
      # `SPLINE(malformed)` (from `tally_refusal`), one drawn without a descriptor is
      # `SPLINE(rational)` (from here).
      [ pts, closed, spline_curve(hcp, knots, degree, closed, unreadable) ]
    end

    # The spline's own cubics, span by span: the `"p"` descriptor, in DXF model space, or nil.
    #
    # A degree-3 B-spline is a chain of cubic Béziers, so this is an exact rewriting, not a fit:
    # Böhm's knot insertion, done by evaluating each span's blossom at the span's endpoints (see
    # `blossom`). Nothing is sampled and no tolerance is involved.
    #
    # Degree 3 only. The wire form is cubics (§14h). Degree 1 is its own control polygon, which `p`
    # already carries exactly. Degree 2 would elevate exactly and degree 4+ does not reduce, but
    # real files contain only degree 3, so neither is implemented.
    #
    # A rational spline is refused and tallied: a rational cubic is a ratio of polynomials, which
    # no SVG `C` draws, and the thumbnail draws the descriptor instead of the points. `p` still
    # carries the true curve, since `de_boor` evaluates in homogeneous coordinates.
    #
    # The test is on `hcp`, not the file's code 41 or rational flag: `homogeneous` substitutes 1.0
    # for an unusable weight run, so those files draw the unweighted curve, which a cubic spells
    # exactly. The homogeneous control points are what was evaluated, so they cannot disagree with
    # the drawing.
    def spline_curve(hcp, knots, degree, closed, unreadable)
      return nil unless degree == BEZIER_DEGREE
      return tally_rational_spline(unreadable) if hcp.any? { |(_x, _y, w)| w != 1.0 }

      segments = nil
      degree.upto(hcp.length - 1) do |span|
        lo = knots[span]
        hi = knots[span + 1]
        # The same non-empty-span test `flatten_spline` makes, and it must stay the same: a
        # repeated knot is a continuity statement, and one leg counting it would put a `C` in
        # the path with no points under it.
        next if hi <= lo

        bez = (0..degree).map { |i| blossom(([ lo ] * (degree - i)) + ([ hi ] * i), span, degree, hcp, knots) }
        segments ||= [ [ :M, *bez.first ] ]
        segments << [ :C, *bez[1], *bez[2], *bez[3] ]
      end
      return nil if segments.nil?

      # `Z` rather than a repeated point, as in `Lbrn2.curved_segments`: it adds no geometry but
      # makes the drawn <path> a closed subpath, so `.measure-contour` fills it and the contour
      # is clickable in its interior.
      segments << [ :Z ] if closed
      # The same `{ type: … }` shape as the circle and arc descriptors, so each reader has one
      # `case` to extend.
      { type: :path, segments: }
    end

    # The one degree the wire's cubics can carry without loss; see `spline_curve`.
    BEZIER_DEGREE = 3

    RATIONAL_SPLINE = "SPLINE(rational)".freeze

    # Returns nil, so the caller reads as "no descriptor, and here is why".
    def tally_rational_spline(unreadable)
      unreadable[RATIONAL_SPLINE] = (unreadable[RATIONAL_SPLINE] || 0) + 1 if unreadable
      nil
    end

    # Control points as (w·x, w·y, w). The evaluation is homogeneous whether or not the file says
    # it is rational: it is correct for both and cheap, so reading the flag to decide whether to
    # read the weights would only be a branch waiting to be wrong.
    #
    # A weight run that does not match the control points one for one is ignored, not refused:
    # there is no correct reading of it, and the unweighted curve through the same polygon is a
    # real curve, where dropping the contour would be the larger error. A non-positive weight goes
    # the same way (it puts a pole on the curve).
    def homogeneous(cps, raw_weights)
      weights = raw_weights.map { |v| Float(v, exception: false) }
      usable = weights.length == cps.length && weights.all? { |w| w && w.positive? }

      cps.each_with_index.map do |(x, y), i|
        w = usable ? weights[i] : 1.0
        [ x * w, y * w, w ]
      end
    end

    # The whole curve, span by span. Only knot intervals of non-zero width are curve; a repeated
    # knot is a continuity statement, and dividing by its zero width produces NaN coordinates that
    # poison the job box.
    #
    # The span index comes from the iteration, and it is load-bearing: de Boor at u is the curve
    # only when handed the span containing u. Given the wrong span it silently extrapolates a
    # plausible curve of the wrong shape. `dxf_geometry_test.rb` pins it with a two-span fixture.
    #
    # The right-hand endpoint is evaluated with the span that ends there: the piece is continuous
    # up to it, and at the domain's end there is no next span.
    def flatten_spline(hcp, knots, degree)
      pts = []
      degree.upto(hcp.length - 1) do |span|
        lo = knots[span]
        hi = knots[span + 1]
        next if hi <= lo

        pts << de_boor(lo, span, degree, hcp, knots) if pts.empty?
        subdivide_span(pts, de_boor(hi, span, degree, hcp, knots), lo, hi, 0, span, degree, hcp, knots)
      end
      pts
    end

    # How finely a span is flattened, as a relative criterion: the midpoint's distance from the
    # chord over the path length through it. Relative because this traversal does not know the
    # file's scale (see `arc_samples`).
    #
    # 0.01 matches `arc_samples`' flatness (segments turning about 5°); a DXF holds both circles and
    # splines, and they must not disagree about how round a curve is.
    #
    # This knob decides the payload size. On the largest real file the payload exceeds the budget
    # even at the floor (every span reduced to its chord), so coarsening cannot rescue it while it
    # costs accuracy; the ratio is set by the accuracy `Geometry::SIMPLIFY_TOLERANCE` already
    # promises, and the overrun is reported rather than paid for in accuracy. The spline's own
    # cubics (`spline_curve`) are exact at any flatness and do not depend on this.
    #
    # Depth is bounded at both ends. The floor of one splits every span at least once before the
    # flatness test is trusted: an S-shaped cubic can have its midpoint exactly on its chord. The
    # ceiling bounds the payload (one real spline holds hundreds of spans). Hitting it is not a
    # refusal: the curve still draws, slightly coarser, as MAX_ARC_SAMPLES clamps an arc.
    SPLINE_FLATNESS_RATIO = 0.01
    MIN_SPLINE_DEPTH = 1
    MAX_SPLINE_DEPTH = 6

    # Appends the points of [lo, hi] after its start, which the caller holds, ending at `p_hi`.
    # Recursive rather than an explicit stack because the depth is bounded by MAX_SPLINE_DEPTH.
    def subdivide_span(pts, p_hi, lo, hi, depth, span, degree, hcp, knots)
      p_lo = pts.last
      mid = (lo + hi) / 2.0
      p_mid = de_boor(mid, span, degree, hcp, knots)

      if depth >= MAX_SPLINE_DEPTH || (depth >= MIN_SPLINE_DEPTH && flat_enough?(p_lo, p_mid, p_hi))
        pts << p_hi
      else
        subdivide_span(pts, p_mid, lo, mid, depth + 1, span, degree, hcp, knots)
        subdivide_span(pts, p_hi, mid, hi, depth + 1, span, degree, hcp, knots)
      end
    end

    # Is the chord a·b a good enough stand-in for the curve through m?
    #
    # Measured against the path length through m, not the chord. On a hairpin the chord is near
    # zero, so a chord-relative test divides a real deviation by nothing and calls the loop flat;
    # the path length is the loop's own size and correctly refuses.
    def flat_enough?(a, m, b)
      (ax, ay), (mx, my), (bx, by) = a, m, b
      len = Math.hypot(mx - ax, my - ay) + Math.hypot(bx - mx, by - my)
      return true if len.zero?

      chord = Math.hypot(bx - ax, by - ay)
      # Perpendicular distance from m to the chord via the cross product; for a degenerate chord,
      # m's distance from the shared endpoint, which is the loop's height.
      deviation = chord.zero? ? Math.hypot(mx - ax, my - ay)
                              : (((mx - ax) * (by - ay)) - ((my - ay) * (bx - ax))).abs / chord
      deviation <= SPLINE_FLATNESS_RATIO * len
    end

    # De Boor on the span the caller selected, in homogeneous coordinates: the blossom below with
    # `u` handed to every level.
    def de_boor(u, span, degree, hcp, knots)
      blossom(Array.new(degree, u), span, degree, hcp, knots)
    end

    # The de Boor recurrence with one parameter per level, which is the polar form (blossom) of the
    # polynomial this span carries:
    #
    #   d[j] = P[j + span - p]                                        for j = 0..p
    #   for r in 1..p, for j in p.downto(r):
    #     a = (u[r] - U[j+span-p]) / (U[j+1+span-r] - U[j+span-p])
    #     d[j] = (1-a)·d[j-1] + a·d[j]
    #
    # Classical de Boor is the case where every u[r] is equal (`de_boor` above). One recurrence,
    # never a second copy: the flattened points and the drawn cubics must describe the same curve.
    #
    # Why this gives the Bézier control points: the blossom is symmetric and affine in each
    # argument, and `f(u_k, …, u_k, u_{k+1}, …, u_{k+1})` with `i` copies of the span's right end is
    # the i-th Bézier point of the segment over `[u_k, u_{k+1}]`.
    #
    # A zero denominator is a repeated knot, not an error: that d[j] carries no weight here, so
    # `a = 0` selects d[j-1]. Every clamped vector reaches it.
    #
    # The homogeneous divide happens once, at the end: the recurrence is linear in (w·x, w·y, w),
    # and not in projected coordinates.
    def blossom(params, span, degree, hcp, knots)
      dx = Array.new(degree + 1)
      dy = Array.new(degree + 1)
      dw = Array.new(degree + 1)
      (0..degree).each do |j|
        x, y, w = hcp[j + span - degree]
        dx[j] = x
        dy[j] = y
        dw[j] = w
      end

      (1..degree).each do |r|
        u = params[r - 1]
        degree.downto(r) do |j|
          lo = knots[j + span - degree]
          den = knots[j + 1 + span - r] - lo
          a = den.zero? ? 0.0 : (u - lo) / den
          b = 1.0 - a
          dx[j] = (b * dx[j - 1]) + (a * dx[j])
          dy[j] = (b * dy[j - 1]) + (a * dy[j])
          dw[j] = (b * dw[j - 1]) + (a * dw[j])
        end
      end

      w = dw[degree]
      w.zero? ? [ dx[degree], dy[degree] ] : [ dx[degree] / w, dy[degree] / w ]
    end

    # How many segments to flatten an arc of `radius` spanning `radians` into.
    #
    # Bounded by relative sagitta rather than an absolute mm error, because this runs in the file's
    # own units and the traversal does not know the scale (see `each_geometry`). Chord sagitta for
    # n segments is r(1 - cos(θ/2n)); holding it under SAGITTA_RATIO of the radius makes the
    # flattening equally accurate on a 2 mm hole and a 2 m sheet.
    #
    # Rounded up to a multiple of 4 so a full circle's axis extents are sampled exactly, and the
    # bbox, and so `d`, is the true diameter (as `Lbrn2::ELLIPSE_SAMPLES`).
    SAGITTA_RATIO = 0.001
    MIN_ARC_SAMPLES = 8
    MAX_ARC_SAMPLES = 512

    def arc_samples(_radius, radians)
      # 1 - cos(θ/2n) <= ratio  =>  n >= θ / (2 * acos(1 - ratio))
      n = (radians / (2 * Math.acos(1 - SAGITTA_RATIO))).ceil
      n = n.clamp(MIN_ARC_SAMPLES, MAX_ARC_SAMPLES)
      n += (4 - (n % 4)) % 4
      n
    end

    # ---- header / tables ---------------------------------------------------------------

    # Millimetres per drawing unit, from the header's $INSUNITS: the one place a DXF's numbers
    # become physical. Wrong, every measurement is off by a constant factor while the drawing
    # looks perfect.
    #
    # 0 (unitless) or absent resolves to millimetres, by choice: the file does not say, laser and
    # CNC sources are overwhelmingly mm, and maker tools routinely omit the header. A file in
    # inches without $INSUNITS reads 25.4x small; the format gives no way to know, and the
    # alternative is not measuring DXF at all.
    INSUNITS_MM = {
      1 => 25.4,        # inches
      2 => 304.8,       # feet
      4 => 1.0,         # millimetres
      5 => 10.0,        # centimetres
      6 => 1000.0,      # metres
      8 => 0.0000254,   # microinches
      9 => 0.0254,      # mils
      10 => 914.4,      # yards
      12 => 0.000001,   # nanometres
      13 => 0.001,      # microns
      14 => 100.0       # decimetres
    }.freeze

    DEFAULT_MM_PER_UNIT = 1.0

    def mm_per_unit(pairs)
      code = header_int(pairs, "$INSUNITS")
      INSUNITS_MM.fetch(code, DEFAULT_MM_PER_UNIT)
    end

    # The integer value of a header variable, or nil. A header var is a (9, "$NAME") pair followed
    # by its typed value pair, for $INSUNITS a (70, int).
    def header_int(pairs, name)
      idx = pairs.index { |(code, value)| code == 9 && value == name }
      return nil if idx.nil?

      found = pairs[(idx + 1)..(idx + 4)]&.find { |(code, _)| code == 70 }
      found && Integer(found.last, exception: false)
    end

    # Layer name -> "#rrggbb", from the TABLES section's LAYER records (code 2 = name, code 62 =
    # AutoCAD Color Index). The layer table is where a DXF's colours live: an entity's own 62 is
    # usually absent or 256 (BYLAYER).
    def layer_colors(pairs)
      layer_records(pairs).each_with_object({}) do |(name, aci), out|
        hex = aci_color(aci)
        out[name] = hex if hex
      end
    end

    # Layers switched off, recorded as a negative colour index on the table entry.
    def layers_off(pairs)
      layer_records(pairs).filter_map { |(name, aci)| name if aci&.negative? }.to_set
    end

    # [[name, aci_or_nil], ...] for every LAYER record in the TABLES section.
    #
    # Walks the pairs directly rather than through `parse_document`, which collects only drawable
    # ENTITY_TYPES; adding LAYER there would hand non-drawable records to every drawing consumer.
    def layer_records(pairs)
      out = []
      current = nil
      pairs.each do |(code, value)|
        if code.zero?
          out << current if current && current.first
          current = value == "LAYER" ? [ nil, nil ] : nil
        elsif current
          current[0] = value if code == 2
          current[1] = Integer(value, exception: false) if code == 62
        end
      end
      out << current if current && current.first
      out
    end

    # The standard AutoCAD Color Index entries, and only those: 1-9 and the 250-255 grey ramp. The
    # other 240 are an HSV lattice not reproduced from memory; an index outside this table returns
    # nil and the client draws black, which claims nothing.
    #
    # 7 is black here, not white: ACI 7 contrasts with the viewport background, and the Measure
    # view draws on a light stage. It matches this renderer's STROKE default.
    ACI = {
      1 => "#ff0000", 2 => "#ffff00", 3 => "#00ff00", 4 => "#00ffff",
      5 => "#0000ff", 6 => "#ff00ff", 7 => "#000000", 8 => "#808080", 9 => "#c0c0c0",
      250 => "#333333", 251 => "#5b5b5b", 252 => "#848484",
      253 => "#adadad", 254 => "#d6d6d6", 255 => "#ffffff"
    }.freeze

    def aci_color(aci) = aci && ACI[aci.abs]

    # ---- SVG (the thumbnail) -----------------------------------------------------------

    def to_svg(dxf_bytes, size: 512) = drawing(dxf_bytes, size:).first

    # One lex, one walk, two answers: the thumbnail's SVG and the drawing's size in mm. The size is
    # the box of the very points drawn, scaled by $INSUNITS, equal to DxfGeometry's job box
    # (pinned in dxf_geometry_test.rb). Measured here rather than by calling DxfGeometry, which
    # would lex the file a second time per render (§14h).
    def drawing(dxf_bytes, size: 512)
      pairs = tokenize(dxf_bytes)
      colors = layer_colors(pairs)
      bbox = BBox.new
      els = []

      each_geometry(pairs) do |layer, points, closed, curve, _object_id|
        flipped = points.map { |(x, y)| flip(x, y) }
        flipped.each { |(x, y)| bbox.add(x, y) }
        els << element_svg(flipped, closed, curve, colors[layer] || STROKE)
      end

      [ wrap_svg(els, bbox, size), bbox.size_mm(mm_per_unit(pairs)) ]
    end

    # The exact primitive where `curve` offers one, else the flattened points; see
    # `each_geometry`.
    def element_svg(flipped, closed, curve, stroke)
      case curve && curve[:type]
      when :circle then circle_svg(curve, stroke)
      when :arc    then arc_svg(curve, stroke)
      when :path   then path_svg(curve, stroke)
      else              polyline_svg(flipped, closed, stroke)
      end
    end

    def circle_svg(curve, stroke)
      fx, fy = flip(curve[:cx], curve[:cy])
      %(<circle cx="#{n(fx)}" cy="#{n(fy)}" r="#{n(curve[:r])}" fill="none" ) +
        %(stroke="#{stroke}" stroke-width="0.5"/>)
    end

    # A full turn is drawn as a circle, the same branch `DxfGeometry.curve_to_client_space` takes:
    # `arc_points` resolves a0 == a1 to a 360 sweep, so the start and end points below would be
    # identical, and SVG omits an arc whose endpoints coincide. The shape would silently vanish.
    #
    # `>=`, not `==`: `transform_curve` carries `sweep` across a block placement unchanged, and this
    # must read the same threshold as the payload, or a full-turn arc in an INSERT would draw one
    # way and measure another.
    def arc_svg(curve, stroke)
      return circle_svg(curve, stroke) if curve[:sweep] >= 360

      r = curve[:r]
      sx = curve[:cx] + (r * Math.cos(curve[:a0] * Math::PI / 180))
      sy = curve[:cy] + (r * Math.sin(curve[:a0] * Math::PI / 180))
      ex = curve[:cx] + (r * Math.cos(curve[:a1] * Math::PI / 180))
      ey = curve[:cy] + (r * Math.sin(curve[:a1] * Math::PI / 180))
      ps = flip(sx, sy); pe = flip(ex, ey)
      large = curve[:sweep] > 180 ? 1 : 0
      # Y-flip reverses orientation, so the sweep flag flips from CCW (1) to 0.
      %(<path d="M #{n(ps[0])} #{n(ps[1])} A #{n(r)} #{n(r)} 0 #{large} 0 #{n(pe[0])} #{n(pe[1])}" ) +
        %(fill="none" stroke="#{stroke}" stroke-width="0.5"/>)
    end

    # A spline's own cubics, drawn as declared, as `circle_svg` and `arc_svg` do for theirs, so the
    # picture is the file's curve at any zoom. It is also smaller: here the cubic replaces the span's
    # samples rather than riding beside them as in the payload.
    #
    # The Y-flip happens here, as in `circle_svg` and `arc_svg`: the traversal yields model space,
    # so every drawing leg applies its own.
    def path_svg(curve, stroke)
      d = curve[:segments].map do |(cmd, *nums)|
        [ cmd, *nums.each_slice(2).flat_map { |(x, y)| flip(x, y) }.map { |v| n(v) } ].join(" ")
      end.join(" ")
      %(<path d="#{d}" fill="none" stroke="#{stroke}" stroke-width="0.5"/>)
    end

    def polyline_svg(flipped, closed, stroke)
      # An open two-point contour is drawn as a <line>, which keeps the thumbnail's output the
      # same as when it was drawn entity by entity.
      if !closed && flipped.length == 2
        (x1, y1), (x2, y2) = flipped
        return %(<line x1="#{n(x1)}" y1="#{n(y1)}" x2="#{n(x2)}" y2="#{n(y2)}" ) +
               %(stroke="#{stroke}" stroke-width="0.5"/>)
      end

      # A closed contour arrives with its first point repeated as its last (see polyline_points);
      # <polygon> closes itself, so the duplicate is dropped for drawing.
      pts = closed ? flipped[0..-2] : flipped
      tag = closed ? "polygon" : "polyline"
      attr = pts.map { |(x, y)| "#{n(x)},#{n(y)}" }.join(" ")
      %(<#{tag} points="#{attr}" fill="none" stroke="#{stroke}" stroke-width="0.5"/>)
    end

    # ---- lexing / entity records -------------------------------------------------------

    # DXF is (code, value) pairs on alternating lines. Tolerant of CRLF and leading spaces.
    #
    # Never line-grep a DXF to measure one: `grep -E "^SPLINE$"` cannot match a CRLF file, and a
    # value line is half a record. Count by walking the pairs.
    def tokenize(bytes)
      lines = bytes.to_s.b.force_encoding("UTF-8").scrub.split(/\r\n|\r|\n/)
      pairs = []
      i = 0
      while i + 1 < lines.length
        code = lines[i].strip
        value = lines[i + 1]
        pairs << [ code.to_i, value.to_s.strip ] if code.match?(/\A-?\d+\z/)
        i += 2
      end
      pairs
    end

    # Walk the pairs, slicing them into entity records keyed by their group codes, and return
    # `[top_level_entities, blocks]`, `blocks` being `name => { base:, entities: }`. Entity types
    # this parser cannot draw are dropped, and `unreadable:` is where their names survive (see
    # `unreadable?`).
    #
    # It tracks which section it is in. `tokenize` returns every pair in the file, so without this
    # a BLOCKS-section entity would be drawn as a top-level shape at its definition coordinates
    # (once, however many times it is placed). The fixture asserts the shape count, because a test
    # asserting only "the inserted copy appears" passes while that ghost still draws.
    #
    # A block is collected only inside a labelled `BLOCKS` section, and the direction of that
    # caution is the argument. Keying on `BLOCK`/`ENDBLK` markers alone would let a stray `BLOCK` in
    # ENTITIES swallow the rest of the drawing, silently. Requiring the label fails the other way:
    # an unlabelled BLOCKS section draws ghosts and its INSERTs report `INSERT(unknown-block)`.
    # That failure is bounded; data loss is not.
    #
    # TABLES and OBJECTS records still arrive on the same `0`-code stream, which `unreadable?` has
    # to account for: section tracking places BLOCK bodies, it does not narrow the walk.
    BLOCKS_SECTION = "BLOCKS".freeze

    def parse_document(pairs, unreadable: nil)
      top = []
      blocks = {}
      section = nil
      block = nil    # the block record currently being DEFINED, or nil outside BLOCK/ENDBLK
      pending = nil  # the structural record still absorbing codes: :section or :block
      current = nil  # the drawable entity record still absorbing codes

      pairs.each do |(code, value)|
        if code.zero? # a "0" code starts a new entity (or section marker)
          (block ? block[:entities] : top) << current if current
          current = nil
          pending = nil

          case value
          when "SECTION"
            section = nil
            pending = :section
          when "ENDSEC"
            section = nil
            block = nil
          when "BLOCK"
            block = nil
            pending = :block if section == BLOCKS_SECTION
          when "ENDBLK"
            block = nil
          else
            # VERTEX is captured too (not drawn itself) so old-style POLYLINE can reclaim its
            # points; see fold_polyline_vertices.
            current =
              if ENTITY_TYPES.include?(value) || value == "VERTEX"
                { type: value, codes: Hash.new { |h, k| h[k] = [] } }
              else
                unreadable[value] = (unreadable[value] || 0) + 1 if unreadable && unreadable?(value)
                nil
              end
          end
        elsif pending == :section
          section = value if code == 2
        elsif pending == :block
          # A BLOCK header's `2` is its name and its `10`/`20` its base point; the name arrives
          # first. A header with no `2` defines nothing, and its body falls through to `top`
          # rather than being lost.
          case code
          when 2  then block ||= (blocks[value] ||= { base: [ 0.0, 0.0 ], entities: [] })
          when 10 then block[:base][0] = Float(value, exception: false) || 0.0 if block
          when 20 then block[:base][1] = Float(value, exception: false) || 0.0 if block
          end
        elsif current
          current[:codes][code] << value
        end
      end
      (block ? block[:entities] : top) << current if current

      [ fold_polyline_vertices(top),
        blocks.transform_values { |b| b.merge(entities: fold_polyline_vertices(b[:entities])) } ]
    end

    # The entities a drawing places directly, without the block definitions: `parse_document`'s
    # first half, for a caller (and `dxf_test.rb`) wanting one list.
    def parse_entities(pairs, unreadable: nil) = parse_document(pairs, unreadable:).first

    # Is a `0`-code value an entity type we met and could not draw, as opposed to something that
    # was never geometry?
    #
    # Every section's records reach this predicate, so `STRUCTURAL` covers both the markers that
    # open and close a section, table, block or vertex run, and the record types TABLES and OBJECTS
    # are made of (`LAYER`, `BLOCK_RECORD`, `VISUALSTYLE`, ...). Reporting those as undrawn geometry
    # would be a louder lie than silence.
    #
    # A skip-list, not an allowlist, and the direction of the mistake is the argument. Here a missed
    # entry only adds a name to a status line. An allowlist of "types we have heard of" would
    # silently drop the next unknown drawable type again. A miss is noise, and noise is the side to
    # be wrong on.
    #
    # VERTEX is not here because it never reaches this: `parse_document` keeps it as a POLYLINE's
    # points.
    STRUCTURAL = %w[
      SECTION ENDSEC EOF TABLE ENDTAB BLOCK ENDBLK SEQEND CLASS
      APPID BLOCK_RECORD DIMSTYLE LAYER LTYPE STYLE UCS VIEW VPORT
      DICTIONARY ACDBDICTIONARYWDFLT ACDBPLACEHOLDER DICTIONARYVAR XRECORD
      LAYOUT PLOTSETTINGS MLINESTYLE VISUALSTYLE SCALE MATERIAL TABLESTYLE
      CELLSTYLEMAP SORTENTSTABLE GROUP IDBUFFER FIELD FIELDLIST DATATABLE
      LAYER_INDEX SPATIAL_INDEX SPATIAL_FILTER RASTERVARIABLES WIPEOUTVARIABLES
      IMAGEDEF IMAGEDEF_REACTOR ACAD_PROXY_OBJECT SUNSTUDY VBA_PROJECT
    ].to_set.freeze

    def unreadable?(value) = !value.empty? && !STRUCTURAL.include?(value)

    # Old-style POLYLINE (as opposed to LWPOLYLINE) stores its points in the VERTEX entities that
    # follow it, terminated by SEQEND, not in its own group codes. Each run of VERTEX points is
    # attached to the preceding POLYLINE as :verts and the VERTEX records dropped. LWPOLYLINE is
    # untouched: its points are inline repeated 10/20 codes.
    #
    # A VERTEX's own `42` (its bulge) rides along as an optional third element. A VERTEX is a
    # record, so its codes hash answers "this vertex's bulge" unambiguously (see `bulge_arc`). Kept
    # as the raw string, like x and y, so `polyline_points` is the one place values become numbers.
    def fold_polyline_vertices(entities)
      out = []
      poly = nil
      entities.each do |e|
        case e[:type]
        when "POLYLINE"
          e[:verts] = []
          poly = e
          out << e
        when "VERTEX"
          next unless poly

          x = e[:codes][10].first
          y = e[:codes][20].first
          poly[:verts] << [ x, y, e[:codes][42].first ] if x && y
        else
          poly = nil
          out << e
        end
      end
      out
    end

    # The types `parse_document` keeps the codes of. INSERT draws nothing itself and never reaches
    # `flatten`; it is here because a record whose codes are dropped cannot be expanded. Being here
    # silences the type-based tally for it, which is why `emit_insert` names every refusal.
    ENTITY_TYPES = %w[LINE LWPOLYLINE POLYLINE CIRCLE ARC SPLINE INSERT].freeze

    # First value for a group code, as Float; nil when absent/unparseable.
    def f1(list)
      return nil if list.nil? || list.empty?

      Float(list.first, exception: false)
    end

    # DXF is Y-up; SVG is Y-down. Flip Y so the thumbnail renders right-side up.
    def flip(x, y) = [ x, -y ]

    def n(val)
      return "0" if val.nil?

      r = val.round(3)
      (r == r.to_i ? r.to_i : r).to_s
    end

    def wrap_svg(elements, bbox, size)
      vb = bbox.viewbox(fallback: size)
      body = elements.join("\n  ")
      <<~SVG
        <svg xmlns="http://www.w3.org/2000/svg" width="#{size}" height="#{size}" viewBox="#{vb}">
          #{body}
        </svg>
      SVG
    end

    # Bounding box over transformed SVG coords. The same shape as Lbrn2's, kept local so the two
    # renderers do not couple.
    class BBox
      def initialize
        @min_x = @min_y = Float::INFINITY
        @max_x = @max_y = -Float::INFINITY
      end

      def add(x, y)
        return if x.nil? || y.nil?

        @min_x = x if x < @min_x
        @min_y = y if y < @min_y
        @max_x = x if x > @max_x
        @max_y = y if y > @max_y
      end

      def empty? = @min_x == Float::INFINITY

      # The drawn extent in mm, rounded as Geometry rounds a job box, or nil when nothing was drawn.
      def size_mm(scale)
        return nil if empty?

        { "width" => ((@max_x - @min_x) * scale).round(Previews::Geometry::PRECISION),
          "height" => ((@max_y - @min_y) * scale).round(Previews::Geometry::PRECISION) }
      end

      def viewbox(fallback:)
        return "0 0 #{fallback} #{fallback}" if empty?

        pad = 2.0
        w = [ @max_x - @min_x, 1.0 ].max + (pad * 2)
        h = [ @max_y - @min_y, 1.0 ].max + (pad * 2)
        fmt = ->(v) { r = v.round(3); r == r.to_i ? r.to_i : r }
        "#{fmt.call(@min_x - pad)} #{fmt.call(@min_y - pad)} #{fmt.call(w)} #{fmt.call(h)}"
      end
    end
  end
end
