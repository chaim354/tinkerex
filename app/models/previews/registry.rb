module Previews
  # The renderer seam: maps a file extension → a renderer object (bytes in → asset out).
  #
  # A renderer is any object responding to:
  #   - available? → Boolean   (is the underlying toolchain present on this box?)
  #   - render(bytes, size:) → { bytes:, content_type:, width:, height: }
  #
  # Every format registers the same way, behind its own `available?` capability check.
  module Registry
    module_function

    # Formats with a renderer of their own. Text files are derived below and this hash is merged
    # over them, so an explicit entry always wins.
    FORMAT_RENDERERS = {
      "svg"   => Previews::Svg,
      "lbrn2" => Previews::Lbrn2,   # LightBurn XML → SVG → reuse Svg   (Nokogiri, MIT)
      "lbrn"  => Previews::Lbrn2,
      "dxf"   => Previews::Dxf,     # DXF entities → SVG → reuse Svg    (pure Ruby)
      "3mf"   => Previews::ThreeMf, # extract embedded thumbnail.png    (rubyzip, BSD-2)
      "mage"  => Previews::Mage,     # MillMage XML → embedded <Thumbnail> base64 PNG
      "stl"   => Previews::Stl,     # pure-CPU euc rasterizer (no GL/Mesa) — stl-thumbnailer
      "obj"   => Previews::Mesh,    # F3D headless PNG                  (f3d BSD-3 subprocess)
      "step"  => Previews::Mesh,    # STEP/IGES/BREP via F3D's OCCT plugin — OCCT (LGPL)
      "stp"   => Previews::Mesh,    # stays process-isolated in the f3d subprocess.
      "iges"  => Previews::Mesh,
      "igs"   => Previews::Mesh,
      "brep"  => Previews::Mesh,
      # Read off `f3d --list-readers` on the shipped F3D: gltf/glb/ply/wrl/3ds are native,
      # off/dae/fbx come from the assimp plugin.
      #
      # The browser viewer's list (`FileAttachment::VIEWABLE_3D_EXTS`) is longer on purpose:
      # `3dm`, `amf` and `fcstd` have no F3D reader, and registering them would create a row and a
      # job for a render that can only fail. `3mf` has a better renderer of its own (ThreeMf).
      "gltf"  => Previews::Mesh,
      "glb"   => Previews::Mesh,
      "ply"   => Previews::Mesh,
      "off"   => Previews::Mesh,
      "dae"   => Previews::Mesh,
      "wrl"   => Previews::Mesh,
      "3ds"   => Previews::Mesh,
      "fbx"   => Previews::Mesh,
      # Images also preview inline in the detail view; this gives the grid a uniform raster.
      "png"   => Previews::ImageThumb, # raster images → downscaled PNG (vipsthumbnail subprocess)
      "jpg"   => Previews::ImageThumb,
      "jpeg"  => Previews::ImageThumb,
      "gif"   => Previews::ImageThumb,
      "webp"  => Previews::ImageThumb,
      "bmp"   => Previews::ImageThumb,
      # Not inline on the file page (FileAttachment::INLINE_IMAGE_EXTS), so the thumbnail is the
      # picture the page shows.
      "heic"  => Previews::ImageThumb,
      "heif"  => Previews::ImageThumb,
      "tif"   => Previews::ImageThumb,
      "tiff"  => Previews::ImageThumb,
      "pdf"   => Previews::Pdf,       # page 1 → PNG via pdfium (BSD-3 binary; CLAUDE.md §9)
      # Registered by name and refused by content: the renderer answers `unsupported` unless the
      # bytes start `%PDF-`. GerberZip below has the same shape.
      "ai"    => Previews::Pdf,
      # An HTML page's tile is a drawing, not its source. The one overlap with TextThumb's text
      # extensions, merged over it, pinned in registry_test.rb; TextThumb::EXTENSIONS subtracts it.
      "html"  => Previews::HtmlThumb,
      # Derived from the `pcb` role, never listed twice; see Gerber::EXTENSIONS.
      **Previews::Gerber::EXTENSIONS.index_with { Previews::Gerber },
      # A zipped export is a board (files-preview.md): registered by name and refused by content.
      # A Gerber zip renders its top side, any other zip ends `unsupported` after one bounded read.
      "zip"   => Previews::GerberZip
    }.freeze

    # ext (frozen string) => renderer module/object.
    #
    # Text files are derived from TextThumb's vocabulary, not listed, so every extension
    # `FilesController#preview_kind` treats as text also gets a grid thumbnail. A hand-written
    # list here drifts from that vocabulary.
    #
    # The merge direction is load-bearing: FORMAT_RENDERERS goes on top, so a text extension that
    # gains a renderer of its own keeps it. `renderer_contract_test.rb` asserts every renderer's
    # EXTENSIONS resolve back through `.for`, so a shadowed claim goes red.
    #
    # This changes the grid, never the detail page: `preview_kind`'s `:text` branch returns
    # before its `:thumbnail` branch.
    RENDERERS = Previews::TextThumb::EXTENSIONS
                  .index_with { Previews::TextThumb }
                  .merge(FORMAT_RENDERERS)
                  .freeze

    # Resolve by raw extension (case-insensitive, leading dot tolerated). nil if none.
    def for(ext)
      return nil if ext.nil?
      RENDERERS[ext.to_s.downcase.delete_prefix(".")]
    end

    # Resolve from a filename or node path.
    #
    # Extension first, then the extensionless-text basenames (`LICENSE`, `.gitignore`), which an
    # extension lookup can never reach. Without them `Enqueue.call` creates no row and a poll cell
    # spins forever. `FileAttachment::TEXT_BASENAMES` is the one definition of that set.
    #
    # `self.for` is deliberately not given the same fallback: it takes a raw extension, and a
    # caller holding a genuine extension could match a basename by coincidence.
    def for_filename(filename)
      self.for(File.extname(filename.to_s)) || text_by_basename(filename)
    end

    def text_by_basename(filename)
      return nil unless FileAttachment::TEXT_BASENAMES.include?(File.basename(filename.to_s).downcase)

      Previews::TextThumb
    end

    # Can this renderer build this kind on this box? Asked by GeneratePreviewJob before every
    # render and by Tinkerex::Landing before every wall tile, so the landing never shows a tile the
    # library would mark `unsupported`.
    #
    # `available?` asks about the toolchain, which for the 2D vector formats is resvg, because their
    # thumbnail is a rasterised SVG. Their Measure payload needs nothing external, so gating it on
    # `available?` would mark a measurable file `unsupported` on a box without the rasteriser.
    #
    # `respond_to?` with a fallback to `available?`, so thumbnail-only renderers are untouched.
    def available_for?(renderer, kind)
      return renderer.available_for?(kind) if renderer.respond_to?(:available_for?)

      renderer.available?
    end

    # Renderers share a `render(bytes, size:)` contract; some also accept `ext:` (to pick the
    # loader) and `kind:`. Accepting `kind:` is not a promise to produce every kind (Mesh takes it
    # only to refuse `model_glb`). Each kwarg is passed only when the signature declares it.
    def render(renderer, bytes, ext:, kind:, size: 512)
      accepted = renderer.method(:render).parameters.select { |t, _| %i[key keyreq].include?(t) }.map(&:last)
      opts = { size: }
      opts[:ext]  = ext  if accepted.include?(:ext)
      opts[:kind] = kind if accepted.include?(:kind)
      renderer.render(bytes, **opts)
    end
  end
end
