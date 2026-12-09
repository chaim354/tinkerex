require "zip"

module Previews
  # 3MF (`.3mf`) → thumbnail PNG.
  #
  # A 3MF file is an OPC/zip container that may embed a 2D thumbnail, and most slicer exports
  # carry one, so the cheapest preview extracts it: the slicer location (`Metadata/thumbnail.png`)
  # first, then the OPC thumbnail relationship, then any image under `Metadata/` or `3D/`.
  #
  # Pure Ruby (rubyzip, BSD-2, CLAUDE.md §9), so `available?` is always true. With no embedded
  # thumbnail it renders the mesh through `Stl` (see the mesh fallback below). It raises
  # NoThumbnail when the file is not a readable zip, or when it has neither a thumbnail nor a
  # readable mesh.
  module ThreeMf
    module_function

    NoThumbnail = Class.new(StandardError)

    EXTENSIONS = %w[3mf].freeze

    # Slicer convention first, then anything PNG-ish under the metadata/asset dirs.
    PREFERRED_PATHS = %w[Metadata/thumbnail.png Metadata/thumbnail.jpg].freeze

    # Bumped in lockstep with `Stl::THUMBNAIL_REVISION`, because the mesh fallback renders through
    # it (a CAD-exported 3MF carries no embedded thumbnail). A renderer whose output another
    # renderer builds must track that renderer's revision, or its cache never invalidates.
    # Embedded thumbnails get re-extracted for nothing on a bump; that is cheap and accepted.
    #
    #   2 -> Z-up, with `Stl` 2
    #   3 -> ink on paper, with `Stl` 3
    THUMBNAIL_REVISION = 3

    def payload_revision(_kind) = THUMBNAIL_REVISION

    # Pure-Ruby zip read → no native toolchain to gate on.
    def available? = true

    # Returns { bytes:, content_type:, width:, height: }. The embedded image is returned
    # verbatim (already a web-renderable PNG/JPEG); width/height come from the PNG/JPEG header
    # when cheaply parseable, else nil. With no embedded image it renders the mesh instead; raises
    # NoThumbnail on an unreadable zip, or when there is neither a thumbnail nor a readable mesh.
    def render(threemf_bytes, size: 512)
      path, bytes = extract_thumbnail(threemf_bytes)
      if bytes
        content_type = path.end_with?(".jpg", ".jpeg") ? "image/jpeg" : "image/png"
        w, h = png_dimensions(bytes)
        return { bytes: bytes.b, content_type:, width: w, height: h }
      end

      # No embedded slicer thumbnail (most CAD-exported 3MFs have none): convert the mesh to a
      # binary STL and reuse the GL-free STL thumbnailer.
      stl = mesh_to_stl(threemf_bytes)
      raise NoThumbnail, "3MF has no embedded thumbnail and no readable mesh" if stl.nil?

      Previews::Stl.render(stl, size:)
    end

    # → [path, bytes] of the chosen embedded thumbnail, or [nil, nil].
    def extract_thumbnail(threemf_bytes)
      Zip::File.open_buffer(StringIO.new(threemf_bytes.b)) do |zip|
        entry = pick_entry(zip)
        return [ nil, nil ] if entry.nil?
        return [ entry.name, entry.get_input_stream.read ]
      end
    rescue Zip::Error => e
      raise NoThumbnail, "3MF is not a readable zip: #{e.message}"
    end

    # Prefer the slicer-standard path; then the OPC-declared thumbnail relationship target;
    # then any PNG/JPEG under Metadata/ or 3D/ (case-insensitive on the extension).
    def pick_entry(zip)
      names = zip.entries.map(&:name)

      PREFERRED_PATHS.each do |p|
        hit = names.find { |n| n.casecmp?(p) }
        return zip.find_entry(hit) if hit
      end

      rel_target = thumbnail_from_rels(zip)
      return zip.find_entry(rel_target) if rel_target && names.include?(rel_target)

      fallback = names.find do |n|
        n =~ %r{\A(Metadata|3D)/.*\.(png|jpe?g)\z}i
      end
      fallback ? zip.find_entry(fallback) : nil
    end

    # OPC relationships declare the package thumbnail via a Thumbnail relationship type in
    # `_rels/.rels`. Resolve its Target (root-relative) so we honor spec-correct placement,
    # not just the slicer convention. Best-effort; nil on any parse miss.
    def thumbnail_from_rels(zip)
      rels = zip.find_entry("_rels/.rels")
      return nil if rels.nil?

      doc = Nokogiri::XML(rels.get_input_stream.read)
      doc.remove_namespaces!
      node = doc.xpath("//Relationship").find do |r|
        r["Type"].to_s.downcase.end_with?("thumbnail")
      end
      return nil if node.nil?

      target = node["Target"].to_s
      target.delete_prefix("/")
    rescue StandardError
      nil
    end

    # --- Mesh fallback: 3MF geometry -> binary STL -> the GL-free STL thumbnailer -----------
    #
    # A 3MF's `3D/*.model` is XML carrying <vertices>/<triangles>. Triangle indices are
    # dereferenced per mesh, so concatenating several meshes is safe. Build-item transforms are
    # ignored: good enough for a single-object thumbnail, the common case.

    # -> binary STL bytes, or nil when there is no usable mesh.
    def mesh_to_stl(threemf_bytes)
      facets = []
      Zip::File.open_buffer(StringIO.new(threemf_bytes.b)) do |zip|
        zip.entries.select { |e| e.name =~ /\.model\z/i }.each do |entry|
          collect_facets(entry.get_input_stream.read, facets)
        end
      end
      return nil if facets.empty?

      build_binary_stl(facets)
    rescue Zip::Error
      nil
    end

    def collect_facets(model_xml, facets)
      doc = Nokogiri::XML(model_xml)
      doc.remove_namespaces!
      doc.xpath("//mesh").each do |mesh|
        verts = mesh.xpath("./vertices/vertex").map { |v| [ v["x"].to_f, v["y"].to_f, v["z"].to_f ] }
        mesh.xpath("./triangles/triangle").each do |t|
          a = verts[t["v1"].to_i]; b = verts[t["v2"].to_i]; c = verts[t["v3"].to_i]
          facets << [ a, b, c ] if a && b && c
        end
      end
    end

    # Binary STL: 80-byte header, uint32 LE triangle count, then per triangle a normal + 3
    # vertices (12 LE float32) + a uint16 attribute-byte-count.
    def build_binary_stl(facets)
      io = StringIO.new.tap(&:binmode)
      io.write("\x00".b * 80)
      io.write([ facets.size ].pack("V"))
      facets.each do |(a, b, c)|
        io.write((triangle_normal(a, b, c) + a + b + c).pack("e12"))
        io.write([ 0 ].pack("v"))
      end
      io.string
    end

    def triangle_normal(a, b, c)
      ux, uy, uz = b[0] - a[0], b[1] - a[1], b[2] - a[2]
      vx, vy, vz = c[0] - a[0], c[1] - a[1], c[2] - a[2]
      nx = (uy * vz) - (uz * vy)
      ny = (uz * vx) - (ux * vz)
      nz = (ux * vy) - (uy * vx)
      len = Math.sqrt((nx * nx) + (ny * ny) + (nz * nz))
      len.zero? ? [ 0.0, 0.0, 0.0 ] : [ nx / len, ny / len, nz / len ]
    end

    # Cheap PNG/JPEG header sniff for natural dimensions; nil when not a PNG IHDR.
    def png_dimensions(bytes)
      head = bytes.b
      return [ nil, nil ] unless head[0, 8] == "\x89PNG\r\n\x1A\n".b

      # IHDR is the first chunk: 8-byte sig, 4-byte length, "IHDR", then width/height (BE u32).
      w, h = head[16, 8].unpack("N2")
      [ w, h ]
    rescue StandardError
      [ nil, nil ]
    end
  end
end
