require "nokogiri"
require "set"
require "base64"

module Previews
  # LightBurn (`.lbrn2`) → SVG → PNG.
  #
  # `.lbrn2` is LightBurn's XML project format: `<LightBurnProject>` with `<CutSetting>`
  # entries (a stroke color per cut, indexed) and `<Shape>` elements (Rect/Ellipse/Path/
  # Group/Text/Bitmap) carrying geometry, an `<XForm>` 2D affine and a `CutIndex` linking
  # the stroke color.
  #
  # We parse the subset needed for a thumbnail (Nokogiri, MIT, CLAUDE.md §9), emit an SVG and
  # rasterise it through `Svg`.
  #
  # The dialect handled is the one LightBurn actually writes, which is not the obvious one. Each
  # of these is load-bearing and handled where noted:
  #   * `<XForm>` is a child element, not an attribute.
  #   * `<VertList>` is `V<x> <y>c0x..c0y..c1x..c1y..`, not `V0x0y0`.
  #   * `<PrimList>` carries the connectivity, including curves.
  #   * A `VertID` with no `<VertList>` instances another shape's geometry.
  # The `real-export.lbrn2` fixture pins all four; `sample.lbrn2` is hand-authored and stays only
  # to prove the older, simpler form still parses.
  #
  # Pure Ruby, so `available?` is always true.
  module Lbrn2
    module_function

    ParseError = Class.new(StandardError)

    # Neither an embedded raster nor a rasterizer to draw the outlines with. The same class Mage
    # and ThreeMf raise for the same condition, so the job classifies one shape.
    NoThumbnail = Class.new(StandardError)

    EXTENSIONS = %w[lbrn2 lbrn].freeze

    DEFAULT_STROKE = "#000000".freeze

    # LightBurn's built-in layer palette, by CutIndex. The file never carries it (see
    # `cut_colors`) and it is compiled into the app, so this table is the only way a layer's real
    # colour reaches our own drawing (the Measure view, where the alternative is flat black).
    #
    # The values are evidence, not guesses: "measured" ones were recovered from real exports'
    # embedded thumbnails; "palette strip" ones were read off LightBurn's layer bar for indices
    # that never occurred, so their hue is reliable and the exact byte less so.
    #
    # The names are ours, not LightBurn's (it identifies a layer only by number). A user's own
    # layer name always wins (see LbrnMetadata#layers).
    #
    # Cosmetic by construction: nothing measures or decides anything from these.
    LAYER_PALETTE = [
      [ "#000000", "Black" ],        # 00 measured
      [ "#0000ff", "Blue" ],         # 01 measured
      [ "#ff0000", "Red" ],          # 02 measured
      [ "#00e000", "Green" ],        # 03 measured
      [ "#d0d000", "Yellow" ],       # 04 measured
      [ "#ff8000", "Orange" ],       # 05 measured
      [ "#00e0e0", "Cyan" ],         # 06 measured
      [ "#ff00ff", "Magenta" ],      # 07 measured
      [ "#b4b4b4", "Light grey" ],   # 08 palette strip
      [ "#0000a0", "Navy" ],         # 09 measured
      [ "#a00000", "Dark red" ],     # 10 measured
      [ "#00a000", "Dark green" ],   # 11 measured
      [ "#a0a000", "Olive" ],        # 12 palette strip
      [ "#c08000", "Amber" ],        # 13 measured
      [ "#00a0ff", "Azure" ],        # 14 palette strip
      [ "#a000a0", "Purple" ],       # 15 measured
      [ "#808080", "Grey" ],         # 16 palette strip
      [ "#868dbb", "Periwinkle" ],   # 17 measured (few samples; matches the strip)
      [ "#c08080", "Dusty rose" ],   # 18 palette strip
      [ "#6070c0", "Slate blue" ],   # 19 palette strip
      [ "#c04060", "Crimson" ],      # 20 palette strip
      [ "#80c080", "Sage" ],         # 21 palette strip
      [ "#f0b98d", "Peach" ],        # 22 measured
      [ "#f6c4e1", "Pale pink" ],    # 23 measured
      [ "#ffa0d0", "Pink" ],         # 24 palette strip
      [ "#602080", "Dark purple" ],  # 25 palette strip
      [ "#a05000", "Brown" ],        # 26 palette strip
      [ "#004754", "Dark teal" ],    # 27 measured
      [ "#a0f0a0", "Mint" ],         # 28 palette strip
      [ "#fff2c8", "Cream" ]         # 29 measured (few samples; matches the strip)
    ].freeze

    # The palette colour for a CutIndex, or nil outside the palette. Out of range is ordinary, not
    # corrupt (LightBurn's tool layers sit past the 30 numbered ones); fall back to DEFAULT_STROKE.
    def layer_color(cut_index) = layer_entry(cut_index)&.first

    # The colour's name, e.g. "Dark teal"; see LAYER_PALETTE.
    def layer_name(cut_index) = layer_entry(cut_index)&.last

    # One table, two readers, so colour and name cannot drift apart.
    def layer_entry(cut_index)
      i = Integer(cut_index.to_s, exception: false)
      LAYER_PALETTE[i] if i && i >= 0 && i < LAYER_PALETTE.length
    end

    IDENTITY = [ 1.0, 0.0, 0.0, 1.0, 0.0, 0.0 ].freeze

    # Curves are flattened for rendering. Even (so t=0.5, a curve's usual extreme, is sampled) and
    # small: a 512 px thumbnail cannot show more, and a big project holds thousands of paths.
    BEZIER_SAMPLES = 12

    # Divisible by 4, so an unrotated ellipse's axis extents are hit exactly.
    ELLIPSE_SAMPLES = 32

    # Unconditionally true, as for Mage: a LightBurn file carries its own full-colour render, and
    # extracting it is pure Ruby. Gating on `Svg.available?` would mark a file whose PNG is right
    # there `unsupported` (terminal) on a box without resvg.
    #
    # Svg and Dxf keep the toolchain gate, and that is consistent: `available?` asks whether this
    # box has any path to a thumbnail, and for them the rasterizer is the only path.
    #
    # No `available_for?` beside it, as in Mage: it could not answer differently.
    # `Registry.available_for?` falls through to `available?`.
    def available? = true

    # Which build of this renderer produced a stored artifact; see `Enqueue.revision_for`.
    #
    # Per kind, not per renderer: this emits two unrelated artifacts from one file, and bumping the
    # geometry payload must not re-render every LightBurn thumbnail in the library. The thumbnail
    # artifact carries `LbrnMetadata` beside its image, so this bumps when the panel's numbers
    # change, not only the picture.
    #
    #   1  original
    #   2  an absent <numPasses> reports 1 pass rather than nothing (see LbrnMetadata#layers)
    #   3  layers carry their LightBurn palette colour, so the panel can show a swatch
    #   4  layers carry a colour name, so an unnamed layer reads "Blue" not "C01"
    #   5  multi-page files: the panel lists each page and its size, the job size is the saved
    #      page's, and the outline fallback draws that page alone. A one-page file's bytes do not
    #      move; the bump is for files with pages.
    THUMBNAIL_REVISION = 5

    def payload_revision(kind)
      kind == "geometry" ? Previews::LbrnGeometry::PAYLOAD_REVISION : THUMBNAIL_REVISION
    end

    # Embedded thumbnail first: LightBurn's own full-colour render beats re-drawing outlines. The
    # geometry parser is the fallback for files with none (older versions, hand-authored files).
    #
    # `kind` selects the artifact. "geometry" is a JSON payload for the Measure view, not an image.
    def render(lbrn2_bytes, size: 512, kind: "thumbnail")
      return Previews::LbrnGeometry.render(lbrn2_bytes) if kind == "geometry"

      meta = Previews::LbrnMetadata.parse(lbrn2_bytes)
      img = Previews::EmbeddedThumbnail.extract(lbrn2_bytes) ||
            outline_thumbnail(lbrn2_bytes, size:)
      img.merge(metadata: meta)
    end

    # The fallback for a file with no embedded raster. It must check for resvg itself, since
    # `available?` does not; otherwise a box without resvg gets an ENOENT from inside the
    # rasterizer instead of a named condition. Named for what it produces, not `geometry`, which in
    # this file means the JSON payload.
    def outline_thumbnail(lbrn2_bytes, size:)
      raise NoThumbnail, "LightBurn file has no embedded thumbnail" unless Previews::Svg.available?

      Previews::Svg.rasterize(to_svg(lbrn2_bytes, size:), size:)
    end

    # Parse a LightBurn document.
    #
    # `huge` is required, not a tuning knob. LightBurn inlines a placed photo as base64 in
    # `Bitmap@Data`, and libxml2 caps a single attribute at 10 MB. Past that `recover` hands back a
    # truncated tree, root intact and every later Shape gone, silently: no geometry, no laser
    # settings, and the regex-based EmbeddedThumbnail still finds its image.
    def parse_document(bytes)
      Nokogiri::XML(bytes) { |c| c.recover.huge }
    end

    # lbrn2 XML -> an SVG string, in a viewBox sized to the shapes' bounding box (Y-flipped:
    # LightBurn is Y-up, SVG Y-down).
    #
    # One page, the one the file was saved on, which is the page LightBurn's embedded thumbnail
    # depicts. Pages share one coordinate space, so drawing them all stacks unrelated designs.
    def to_svg(lbrn2_bytes, size: 512)
      doc = parse_document(lbrn2_bytes)
      raise ParseError, "not a LightBurn project" if doc.root.nil?

      colors = cut_colors(doc)
      elements = []
      bbox = BBox.new

      each_geometry(doc, page: current_page(doc)) do |cut_index, points, closed, ellipse, image|
        points.each { |(x, y)| bbox.add(x, y) }
        stroke = colors[cut_index.to_s] || DEFAULT_STROKE
        # `image` first: a placed photo replaces its outline. Its points are still in the bbox
        # above, so the picture bounds the drawing and the job size either way.
        elements << if image
                      image_svg(image)
        elsif ellipse
                      ellipse_svg(ellipse, stroke)
        elsif closed
                      polygon(points[0..-2], stroke)
        else
                      polyline(points, stroke)
        end
      end

      wrap_svg(elements, bbox, size)
    rescue Nokogiri::XML::SyntaxError => e
      raise ParseError, "lbrn2 XML parse failed: #{e.message}"
    end

    # The one traversal, shared with the metadata modules so the thumbnail and the reported job
    # size can never disagree. Yields every drawable leaf as
    #   (cut_index, [[x, y], ...], closed?, ellipse_or_nil, image_or_nil, object_id,
    #    path_segments_or_nil, page_index)
    # with the points and path segments already transformed into SVG space (composed affine, then
    # Y-flipped).
    #
    # `page:` limits the walk to one page (see `pages`); nil walks every page. The page index is
    # always the last value, so a caller that ignores pages takes fewer block parameters.
    #
    # The ellipse, image and segments are richer renderings of the same points, never a substitute:
    # a measuring caller reads only the points and is correct ignoring all three. At most one of the
    # ellipse and the segments is non-nil, structurally: different arms of `emit_shape`'s case.
    #
    # `object_id` counts non-group `<Shape>` elements in document order. A Group emits nothing and
    # consumes no id. A Text's <BackupPath> reuses its parent Text's id: the outline is the text,
    # so they must group as one object.
    #
    # Ids are distinct per object, not dense; never assume 1..N. The counter ticks in `walk_shapes`
    # before `emit_shape`, which may then yield nothing (a Rect missing W/H, a Text with no
    # BackupPath). Rely on equality only. The counter runs across pages; a `page:` walk counts only
    # its page, so its ids match no other call's.
    #
    # One GeometryIndex for every page, never one per page: instancing crosses pages (a duplicated
    # page's shapes can point back at another page's `<VertList>`), so a per-page index would
    # silently drop them.
    def each_geometry(doc, page: nil, &block)
      return if doc.root.nil?

      index = GeometryIndex.new(doc)
      hidden = hidden_cuts(doc)
      counter = Counter.new
      pages(doc).each do |pg|
        next if page && pg.index != page
        next if pg.node.nil?

        walk_shapes(pg.node, pg.xform, index, hidden, counter, pg.index, &block)
      end
    end

    # The drawn extent in mm, or nil when there is no geometry. It lives beside the walk it
    # measures, so the thumbnail and the reported size cannot come from different geometry; both
    # metadata modules call it. `page: nil` measures every page together, meaningful only for a
    # one-page file; see `page_sizes`.
    def job_size(doc, page: nil)
      bbox = BBox.new
      each_geometry(doc, page:) { |_cut, points, _closed, _ellipse| points.each { |(x, y)| bbox.add(x, y) } }
      size_of(bbox)
    end

    # { page_index => job size or nil } for every page, from one walk: measuring page by page would
    # build the GeometryIndex (the hot path on a large file) once per page.
    def page_sizes(doc)
      boxes = pages(doc).to_h { |pg| [ pg.index, BBox.new ] }
      each_geometry(doc) do |_cut, points, _closed, _ellipse, _image, _id, _segments, page|
        points.each { |(x, y)| boxes[page].add(x, y) }
      end
      boxes.transform_values { |bbox| size_of(bbox) }
    end

    def size_of(bbox)
      w, h = bbox.dimensions
      w && { "width" => w.round(1), "height" => h.round(1) }
    end

    # Pages: LightBurn 2.2 and MillMage 0.9 hold several designs in one file.
    #
    #   * The first page is the root's own `<Shape>` children, where every older file keeps its
    #     shapes, so a one-page file reads as before. Its name is the root's `Page0Name`.
    #   * Every other page is a root-level `<Shape Type="Group" SubType="Page" Name="…">` whose
    #     `<Children>` hold that page's shapes. An empty page is `<Children/>`.
    #   * `CurrentPage` on the root is the 0-based index of the page open at save, and the embedded
    #     `<Thumbnail>` pictures that page alone.
    #   * Layers (`<CutSetting>`) stay at the root and are shared by every page.
    #
    # Pages share one coordinate space, so a page must never be walked as an ordinary Group: every
    # page would be drawn and measured on top of the first. The MillMage saved form is not yet
    # confirmed by a real export, which is why `pages.mage` says it is hand-written.
    Page = Struct.new(:index, :name, :node, :xform)

    def page_group?(shape) = shape["Type"] == "Group" && shape["SubType"] == "Page"

    def pages(doc)
      root = doc.root
      return [] if root.nil?

      first = Page.new(0, root["Page0Name"].presence || "Page 1", root, IDENTITY)
      rest = root.xpath("./Shape[@Type='Group'][@SubType='Page']").each_with_index.map do |group, i|
        Page.new(i + 1, group["Name"].presence || "Page #{i + 2}", group.at_xpath("./Children"), shape_xform(group))
      end
      [ first, *rest ]
    end

    # The page the file was saved on, falling back to the first for an older file or a value that
    # names no page: a stale index must not make a thumbnail draw nothing.
    def current_page(doc)
      i = Integer(doc.root&.[]("CurrentPage").to_s, exception: false)
      i && i >= 0 && i < pages(doc).length ? i : 0
    end

    # `<Shape>` elements, less the page groups: a page is a container the user never drew.
    def shape_count(doc) = doc.xpath("//Shape").count { |s| !page_group?(s) }

    # The metadata modules' page facts, from one walk: the saved page's job size (what the
    # thumbnail beside the panel pictures), and, for a multi-page file, each page's name and size
    # with the saved one marked `current`. nil for a one-page file, so its metadata is unchanged.
    def page_metadata(doc)
      sizes = page_sizes(doc)
      current = current_page(doc)
      list = pages(doc)
      summary = if list.length > 1
        list.map { |pg| { "name" => pg.name, "job" => sizes[pg.index], "current" => (true if pg.index == current) }.compact }
      end
      [ sizes[current], summary ]
    end

    # A mutable counter threaded through the recursive walk. A plain Integer would be copied into
    # each recursive frame, so the parent's count would rewind after a Group and the next sibling
    # would reuse an id spent inside it ([1, 2, 2], not [1, 2, 3]). Pinned by "a shape after a
    # Group keeps counting where the group left off".
    class Counter
      def initialize = @n = 0
      def succ! = (@n += 1)
    end

    # Layers LightBurn itself does not draw.
    #
    # `hide` only. `doOutput="0"` is a different question: "on the canvas but don't fire the
    # laser" (a registration mark), which LightBurn still draws and which still bounds the drawing.
    # `hide` means not on the canvas.
    #
    # Visibility is keyed on (kind, index), never index alone: a file writes both
    # `<CutSetting type="Cut">` and `<CutSetting_Img type="Image">` at the same index, and either
    # can be hidden by itself. Merged by index, a file hiding only its vector side would draw blank.
    def hidden_cuts(doc)
      cut_settings(doc).filter_map do |cs|
        idx = cs["index"] || cs.at_xpath("index")&.[]("Value") || cs.at_xpath("index")&.text
        next if idx.nil? || setting(cs, "hide") != "1"

        cut_key(cs.name == "CutSetting_Img" ? "Bitmap" : nil, idx)
      end.to_set
    end

    # A Bitmap takes its layer from `CutSetting_Img`; every other shape from `CutSetting`.
    def cut_key(shape_type, cut_index)
      "#{shape_type == 'Bitmap' ? 'img' : 'vec'}:#{cut_index}"
    end

    def setting(cs, key)
      cs.at_xpath(key)&.[]("Value") || cs.at_xpath(key)&.text || cs[key]
    end

    # Recursive because a Group's `<XForm>` places its `<Children>`, which carry raw, usually
    # identity coordinates. A flat `//Shape` sweep drops that transform and also hands the Group
    # every descendant vertex, drawing a scribble through them.
    #
    # A page group is skipped, not recursed into: it is walked as its own page from `pages`.
    def walk_shapes(parent, parent_xform, index, hidden, counter, page, &block)
      parent.xpath("./Shape").each do |shape|
        next if page_group?(shape)

        world = compose(parent_xform, shape_xform(shape))

        if shape["Type"] == "Group"
          kids = shape.at_xpath("./Children")
          walk_shapes(kids, world, index, hidden, counter, page, &block) if kids
          next
        end

        # Before the BackupPath below, so hiding a Text hides its outline too.
        next if hidden.include?(cut_key(shape["Type"], layer_index(shape)))

        object_id = counter.succ!
        emit_shape(shape, world, index, object_id, page, &block)

        # A Text stores its rendered outline in `<BackupPath>`, which is not a `<Shape>`, so a
        # `//Shape` sweep would never see text at all.
        #
        # Its `<XForm>` is already in document space (the group and text transforms flattened in),
        # so it composes with nothing. Composing it with the Text's or the groups' transform
        # doubles the translation and throws the text off its position.
        #
        # It reuses its Text's object_id; see each_geometry.
        bp = shape.at_xpath("./BackupPath")
        emit_shape(bp, shape_xform(bp), index, object_id, page, &block) if bp
      end
    end

    # Every arm yields all eight values, nil where an arm has nothing, so the page index always
    # lands in the eighth parameter. A Rect yielding six would hand its page to `segments`.
    def emit_shape(shape, world, index, object_id, page)
      cut = layer_index(shape)

      case shape["Type"]
      when "Rect", "Bitmap"
        # Both are centered on the XForm origin and sized by W/H.
        w = num(shape["W"]); h = num(shape["H"])
        return if w.nil? || h.nil?

        corners = [ [ -w / 2, -h / 2 ], [ w / 2, -h / 2 ], [ w / 2, h / 2 ], [ -w / 2, h / 2 ] ]
        pts = corners.map { |(x, y)| apply(world, x, y) }
        image = shape["Type"] == "Bitmap" ? bitmap_image(shape, world, pts) : nil
        yield cut, pts + [ pts.first ], true, nil, image, object_id, nil, page
      when "Ellipse"
        rx = num(shape["Rx"]); ry = num(shape["Ry"])
        return if rx.nil? || ry.nil?

        # Sampled rather than emitted as cx/rx: a real XForm carries scale and rotation, neither
        # of which survives `apply(xform, 0, 0)` plus raw Rx/Ry. When the transform is
        # axis-aligned the samples collapse back to an exact ellipse; otherwise they stay a polygon.
        pts = (0...ELLIPSE_SAMPLES).map do |i|
          t = i * (2 * Math::PI / ELLIPSE_SAMPLES)
          apply(world, rx * Math.cos(t), ry * Math.sin(t))
        end
        yield cut, pts + [ pts.first ], true, (axis_aligned?(world) ? ellipse_from(pts) : nil), nil, object_id,
              nil, page
      when "Path", "Line"
        verts, prims = index.geometry_for(shape)
        polylines(verts, prims).each do |pts, closed, segments|
          # One `apply` for the vertices and the control points alike, side by side: a control
          # point that misses the affine still yields a well-formed curve that is not the file's.
          # `apply` also carries the Y-flip, so every number goes through it even under identity.
          yield cut, pts.map { |(x, y)| apply(world, x, y) }, closed, nil, nil, object_id,
                segments && place_segments(segments, world), page
        end
      end
    end

    # Each segment's coordinate pairs through `apply`, the command letter untouched. `[:Z]` has no
    # pairs and passes through.
    def place_segments(segments, world)
      segments.map do |(cmd, *nums)|
        [ cmd, *nums.each_slice(2).flat_map { |(x, y)| apply(world, x, y) } ]
      end
    end

    # Which layer a shape belongs to. LightBurn writes `CutIndex`; MillMage writes `OpIndex`,
    # naming the `<Operation>` that cuts the shape. Without the second, every .mage contour lands in
    # one nameless layer in the Measure view.
    #
    # An `||`, not a format branch: the attributes come from different applications and no file
    # carries both.
    def layer_index(shape) = shape["CutIndex"] || shape["OpIndex"]

    # Base64's alphabet, plus the whitespace an XML attribute may wrap it with (the set Ruby's `\s`
    # matches: space, tab, CR, LF, FF, VT).
    #
    # A `String#count` set, not a regex, on purpose. This attribute is the inlined photo,
    # routinely 10-25 MB, and a character-class regex across it can exceed `Regexp.timeout`
    # (1.0 s under Rails' defaults) depending on the machine. `LbrnMetadata.parse`'s rescue would
    # swallow that as nil metadata, while `to_svg` and the Measure payload would fail the preview.
    # `count` with a negated set is C-level and cannot time out. The caller restores the regex's
    # non-empty requirement explicitly, since `count` on "" is 0.
    BITMAP_ALPHABET = "^A-Za-z0-9+/= \t\r\n\f\v".freeze

    def base64ish?(data) = !data.empty? && data.count(BITMAP_ALPHABET).zero?

    # A placed photo, ready to emit as an `<image>`, or nil, meaning "draw the outline instead".
    # Only reachable on files with no `<Thumbnail>` of their own.
    #
    # Three refusals, each falling back to the outline:
    #
    #   * Not axis-aligned: an `<image>` is an upright rectangle, and drawing a rotated photo
    #     upright would put it somewhere it is not. The `Ellipse` arm makes the same call.
    #   * Not base64: `Data` is uploaded bytes about to be interpolated into an SVG attribute, and
    #     a `"` would close the attribute and turn the rest into markup. Requiring the alphabet is
    #     the guard; escaping afterwards would leave open what else needs escaping.
    #   * Not a PNG: `data:image/png` must be true. Checked on the first few characters only,
    #     since the attribute is routinely megabytes and the magic is in the first 8 bytes.
    def bitmap_image(shape, world, pts)
      return nil unless axis_aligned?(world)

      data = shape["Data"].to_s
      return nil unless base64ish?(data)

      b64 = data.gsub(/\s/, "")
      return nil unless Base64.decode64(b64[0, 16].to_s)[0, 8] == Previews::EmbeddedThumbnail::PNG_MAGIC

      xs = pts.map(&:first); ys = pts.map(&:last)
      { href: "data:image/png;base64,#{b64}",
        x: xs.min, y: ys.min, w: xs.max - xs.min, h: ys.max - ys.min }
    end

    # CutIndex (string) -> stroke color "#rrggbb". LightBurn stores the color as a 0xBBGGRR integer
    # (or sometimes "#rgb").
    #
    # Matches every `CutSetting*` element: an image layer is `<CutSetting_Img type="Image">`, and an
    # exact-name match would drop its colour from the laser-settings panel.
    #
    # Expect this to find nothing in the file; that is not a bug. Real exports carry no `<color>`:
    # LightBurn keys a layer's colour off its index from a built-in palette, so everything else
    # falls back to `LAYER_PALETTE`.
    def cut_colors(doc)
      out = {}
      cut_settings(doc).each do |cs|
        idx = cs["index"] || cs.at_xpath("index")&.[]("Value") || cs.at_xpath("index")&.text
        next if idx.nil?

        raw = cs.at_xpath("color")&.[]("Value") || cs.at_xpath("color")&.text || cs["color"]
        # The file's own value wins where it exists: a user can recolour a layer.
        out[idx.to_s] = raw.present? ? normalize_color(raw) : layer_color(idx)
      end
      out.compact
    end

    def cut_settings(doc)
      doc.xpath("//*[starts-with(name(), 'CutSetting')]")
    end

    # The only `#` spellings a colour may have, passed through unchanged. The value is interpolated
    # into `stroke="…"` (#polygon and its siblings), the geometry payload and the laser-settings
    # panel, so any other `#`-prefixed string could close the attribute and inject markup.
    # Unchanged rather than canonicalised, so a valid colour renders the same bytes. LightBurn
    # itself writes the packed integer below.
    HEX_COLOR = /\A#(?:\h{3}|\h{6})\z/

    def normalize_color(raw)
      return DEFAULT_STROKE if raw.nil? || raw.to_s.strip.empty?

      s = raw.to_s.strip
      return s.match?(HEX_COLOR) ? s : DEFAULT_STROKE if s.start_with?("#")

      n = Integer(s, exception: false)
      return DEFAULT_STROKE if n.nil?

      # LightBurn packs colors little-endian as 0x00BBGGRR.
      r = n & 0xFF
      g = (n >> 8) & 0xFF
      b = (n >> 16) & 0xFF
      format("#%02x%02x%02x", r, g, b)
    end

    # The affine for one shape. `<XForm>a b c d e f</XForm>` is the real form; the attribute is
    # still read so the hand-authored `sample.lbrn2` keeps working.
    def shape_xform(shape)
      parse_xform(shape.at_xpath("./XForm")&.text || shape["XForm"])
    end

    # "1 0 0 1 tx ty" (a b c d e f) affine → [a, b, c, d, e, f]; identity on miss.
    def parse_xform(str)
      nums = str.to_s.split.map { |t| Float(t, exception: false) }.compact
      nums.length == 6 ? nums : IDENTITY.dup
    end

    # parent ∘ child — the child's coordinates expressed in the parent's frame.
    def compose(p, c)
      [ (p[0] * c[0]) + (p[2] * c[1]),
        (p[1] * c[0]) + (p[3] * c[1]),
        (p[0] * c[2]) + (p[2] * c[3]),
        (p[1] * c[2]) + (p[3] * c[3]),
        (p[0] * c[4]) + (p[2] * c[5]) + p[4],
        (p[1] * c[4]) + (p[3] * c[5]) + p[5] ]
    end

    # No rotation and no skew, so an ellipse stays axis-aligned under it.
    def axis_aligned?(xform)
      xform[1].abs < 1e-9 && xform[2].abs < 1e-9
    end

    def ellipse_from(pts)
      xs = pts.map(&:first); ys = pts.map(&:last)
      [ (xs.min + xs.max) / 2, (ys.min + ys.max) / 2, (xs.max - xs.min) / 2, (ys.max - ys.min) / 2 ]
    end

    # Apply the affine, then flip Y (LightBurn is Y-up; SVG is Y-down) so emitted points and
    # the bounding box share one coordinate system and the thumbnail renders right-side up.
    def apply(xform, x, y)
      a, b, c, d, e, f = xform
      tx = (a * x) + (c * y) + e
      ty = (b * x) + (d * y) + f
      [ tx, -ty ]
    end

    # One vertex plus its two cubic control points, in absolute coordinates. `c0` is the outgoing
    # handle and `c1` the incoming one, so the cubic from A to B is (A, A.c0, B.c1, B).
    Vertex = Struct.new(:x, :y, :c0, :c1)

    # A shape's own vertices, or nil when it only references shared ones.
    def vertices(shape)
      list = shape.at_xpath("./VertList")
      return parse_vertlist(list.text) if list

      # Older/hand-authored files put the vertices in child <V vx=".." vy=".."> elements.
      nodes = shape.xpath("./V[@vx]")
      return nil if nodes.empty?

      nodes.filter_map do |v|
        x = num(v["vx"]); y = num(v["vy"])
        Vertex.new(x, y, [ x, y ], [ x, y ]) if x && y
      end
    end

    # "V<x> <y>c0x<..>c0y<..>c1x<..>c1y<..>" repeated, e.g.
    #   V-31 2.9915142c0x1c1x1V-31 14c0x1c1x1
    # An omitted control component defaults to the vertex's own matching coordinate (LightBurn
    # writes the placeholder `c0x1c1x1` on corner vertices, whose handles no `L` segment reads).
    #
    # Falls back to the older "V0x0y0V1x100y0" form (index, then xNUM/yNUM), which the two
    # hand-authored fixtures use. They are unambiguous: a real vertex separates x and y with
    # whitespace, the older one with a literal "y".
    NUM = /-?[\d.]+(?:[eE][-+]?\d+)?/
    VERT = /V(#{NUM})\s+(#{NUM})((?:c[01][xy]#{NUM})*)/
    CTRL = /c([01])([xy])(#{NUM})/

    def parse_vertlist(text)
      return [] if text.nil?

      s = text.to_s
      out = s.scan(VERT).filter_map do |(sx, sy, ctrl)|
        x = Float(sx, exception: false); y = Float(sy, exception: false)
        next if x.nil? || y.nil?

        c = { "0x" => x, "0y" => y, "1x" => x, "1y" => y }
        ctrl.to_s.scan(CTRL) { |(n, axis, v)| c["#{n}#{axis}"] = Float(v, exception: false) || c["#{n}#{axis}"] }
        Vertex.new(x, y, [ c["0x"], c["0y"] ], [ c["1x"], c["1y"] ])
      end
      return out if out.any?

      s.scan(/x(#{NUM})\s*y(#{NUM})/).filter_map do |(sx, sy)|
        x = Float(sx, exception: false); y = Float(sy, exception: false)
        Vertex.new(x, y, [ x, y ], [ x, y ]) if x && y
      end
    end

    # Vertices + a PrimList -> one or more contours as [[[x, y], ...], closed?, segments_or_nil].
    #
    # PrimList is the connectivity: "L<a> <b>" a straight segment, "B<a> <b>" a cubic through the
    # two vertices' handles, "LineClosed"/"BezierClosed" a loop over every vertex in order. Absent,
    # it degrades to a single open polyline.
    #
    # The third element is the contour's own segment list, carrying the exact cubics of every `B`
    # op in the same untransformed vertex space as the points, so `emit_shape` pushes both through
    # one `apply`.
    #
    # Per contour, not per shape: a shape splits wherever an op does not continue from the previous
    # one (`prev != ai`), and each part is its own payload entry with its own bbox, so a descriptor
    # covering the whole shape would describe geometry its entry does not contain.
    def polylines(verts, prims)
      return [] if verts.nil? || verts.length < 2

      ops = prim_ops(verts, prims)
      return [ [ verts.map { |v| [ v.x, v.y ] }, false, nil ] ] if ops.empty?

      out = []
      current = nil
      segments = nil
      prev = nil
      ops.each do |(op, ai, bi)|
        a = verts[ai]; b = verts[bi]
        next if a.nil? || b.nil?

        if current.nil? || prev != ai
          out << [ current, segments ] if current
          current = [ [ a.x, a.y ] ]
          segments = [ [ :M, a.x, a.y ] ]
        end
        if op == "B"
          current.concat(bezier_points(a, b))
          # The same four points `bezier_points` samples, unsampled: (a, a.c0, b.c1, b). Kept
          # separate rather than returned from `bezier_points` so the sampler's hot path does not
          # unpack a pair per flattened curve.
          segments << [ :C, *a.c0, *b.c1, b.x, b.y ]
        else
          current << [ b.x, b.y ]
          segments << [ :L, b.x, b.y ]
        end
        prev = bi
      end
      out << [ current, segments ] if current
      out.map do |(pts, segs)|
        closed = pts.length > 2 && pts.first == pts.last
        [ pts, closed, curved_segments(segs, closed) ]
      end
    end

    # A contour's segments, or nil when nothing in it curves: a decision. A run of `L` ops is
    # already described exactly by the points, so a descriptor would restate it on every contour.
    # A contour mixing straight and curved ops keeps all its segments, since the `L`s are how the
    # `C`s are reached. `SvgPath.curved` makes the same decision on the SVG leg.
    #
    # The `Z` adds no geometry (the last segment already lands on the start); it makes the drawn
    # element a closed subpath, so it is fillable and hit-testable.
    def curved_segments(segs, closed)
      return nil unless segs&.any? { |(cmd, *)| cmd == :C }

      closed ? segs + [ [ :Z ] ] : segs
    end

    def prim_ops(verts, prims)
      s = prims.to_s
      if s.match?(/Closed/i)
        op = s.match?(/Bezier/i) ? "B" : "L"
        idx = (0...verts.length).to_a
        return idx.each_cons(2).map { |a, b| [ op, a, b ] } + [ [ op, idx.last, idx.first ] ]
      end

      s.scan(/([LB])(\d+)\s+(\d+)/).map { |(op, a, b)| [ op, a.to_i, b.to_i ] }
    end

    # Cubic (a, a.c0, b.c1, b), sampled for t in (0, 1] — t=0 is already the previous point.
    def bezier_points(a, b)
      x0, y0 = a.x, a.y
      x1, y1 = a.c0
      x2, y2 = b.c1
      x3, y3 = b.x, b.y
      (1..BEZIER_SAMPLES).map do |i|
        t = i.to_f / BEZIER_SAMPLES
        u = 1.0 - t
        uu = u * u; tt = t * t
        [ (uu * u * x0) + (3 * uu * t * x1) + (3 * u * tt * x2) + (tt * t * x3),
          (uu * u * y0) + (3 * uu * t * y1) + (3 * u * tt * y2) + (tt * t * y3) ]
      end
    end

    # Resolves `VertID`/`PrimID` references. LightBurn writes a repeated shape's geometry once and
    # gives every other copy the same VertID with no <VertList> of its own; reading only inline
    # lists silently drops those instances. The two id spaces are independent (one PrimList is
    # legitimately shared by two VertLists).
    class GeometryIndex
      def initialize(doc)
        @verts = {}
        @prims = {}
        doc.xpath("//Shape | //BackupPath").each do |s|
          if (id = s["VertID"]) && !@verts.key?(id) && (v = Lbrn2.vertices(s))
            @verts[id] = v
          end
          if (id = s["PrimID"]) && !@prims.key?(id) && (p = s.at_xpath("./PrimList"))
            @prims[id] = p.text
          end
        end
      end

      # Vertices: the index is consulted before a shape's own inline list, for performance. Parsing
      # a `<VertList>` is a regex scan over what can be megabytes, and the constructor has already
      # parsed every one; inline-first would parse each a second time on the hot path.
      #
      # Safe because a VertID identifies a vertex list (that is what instancing means), so the
      # index cannot shadow a shape's own geometry. If a VertID ever carried more than one inline
      # `<VertList>`, this order would silently draw the wrong shape.
      #
      # Prims stay inline-first on purpose: a `<PrimList>` is read with `.text` and never parsed,
      # so reading it twice costs nothing, and no one has to establish that PrimIDs are unique.
      def geometry_for(shape)
        verts = @verts[shape["VertID"]] || Lbrn2.vertices(shape)
        prims = shape.at_xpath("./PrimList")&.text || @prims[shape["PrimID"]]
        [ verts, prims ]
      end
    end

    def ellipse_svg(ellipse, stroke)
      cx, cy, rx, ry = ellipse
      %(<ellipse cx="#{f(cx)}" cy="#{f(cy)}" rx="#{f(rx)}" ry="#{f(ry)}" ) +
        %(fill="none" stroke="#{stroke}" stroke-width="0.5"/>)
    end

    # `preserveAspectRatio="none"` because LightBurn stretches a placed image to the shape's W/H
    # rather than letterboxing it.
    #
    # No y-flip on the element: `apply` already negates y, which puts the box's visual top at
    # LightBurn's larger Y, where the raster's row 0 belongs. Another flip stands the photo on its
    # head.
    def image_svg(img)
      %(<image x="#{f(img[:x])}" y="#{f(img[:y])}" width="#{f(img[:w])}" height="#{f(img[:h])}" ) +
        %(preserveAspectRatio="none" href="#{img[:href]}"/>)
    end

    def polygon(pts, stroke)
      %(<polygon points="#{points_attr(pts)}" fill="none" stroke="#{stroke}" stroke-width="0.5"/>)
    end

    def polyline(pts, stroke)
      %(<polyline points="#{points_attr(pts)}" fill="none" stroke="#{stroke}" stroke-width="0.5"/>)
    end

    def points_attr(pts)
      pts.map { |(x, y)| "#{f(x)},#{f(y)}" }.join(" ")
    end

    # Compose the final SVG. Empty projects still produce a valid (blank) SVG so the job
    # marks `ready` rather than crashing.
    def wrap_svg(elements, bbox, size)
      vb = bbox.viewbox(fallback: size)
      body = elements.join("\n  ")
      <<~SVG
        <svg xmlns="http://www.w3.org/2000/svg" width="#{size}" height="#{size}" viewBox="#{vb}">
          #{body}
        </svg>
      SVG
    end

    def num(str)
      Float(str, exception: false)
    end

    # Compact float formatting for SVG attributes.
    def f(val)
      return "0" if val.nil?

      r = val.round(3)
      (r == r.to_i ? r.to_i : r).to_s
    end

    # Accumulating bounding box over already-transformed (Y-flipped) SVG coordinates — see
    # `apply`. Used to size the viewBox to the geometry.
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

      # [width, height] of the accumulated box, or nil when empty. Used for the job size.
      def dimensions
        return nil if empty?

        [ @max_x - @min_x, @max_y - @min_y ]
      end

      def viewbox(fallback:)
        return "0 0 #{fallback} #{fallback}" if empty?

        pad = 2.0
        w = [ @max_x - @min_x, 1.0 ].max + (pad * 2)
        h = [ @max_y - @min_y, 1.0 ].max + (pad * 2)
        fmt = ->(v) { (v.round(3) == v.round(3).to_i ? v.round(3).to_i : v.round(3)) }
        "#{fmt.call(@min_x - pad)} #{fmt.call(@min_y - pad)} #{fmt.call(w)} #{fmt.call(h)}"
      end
    end
  end
end
