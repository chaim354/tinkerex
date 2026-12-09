require "open3"
require "tempfile"

module Previews
  # Mesh + CAD (`.obj`, `.gltf`/`.glb`, `.ply`, `.off`, `.dae`, `.wrl`, `.3ds`, `.fbx`,
  # `.step`/`.stp`, `.iges`/`.igs`, `.brep`) -> thumbnail PNG. GLB is an input here, never an
  # output: F3D renders rasters, it does not convert scenes (see `render`).
  #
  # Rendered headless by the F3D CLI (BSD-3), which covers STEP/IGES through its OCCT plugin.
  # It runs as a subprocess on purpose, keeping the LGPL OpenCASCADE dependency out of our process
  # and shipped binary (CLAUDE.md §9).
  #
  # A box without the `f3d` binary (F3D_BIN) marks these `unsupported`, and tests skip.
  module Mesh
    module_function

    RenderError = Class.new(StandardError)

    # Pinned against `f3d --list-readers` on the shipped F3D, not the README. The renderer contract
    # test asserts every entry resolves back through the Registry. `stl` is not here (it routes to
    # Previews::Stl), nor are `3dm`/`amf`/`fcstd`, which the browser viewer reads but F3D cannot.
    EXTENSIONS = %w[obj step stp iges igs brep gltf glb ply off dae wrl 3ds fbx].freeze

    F3D = ENV.fetch("F3D_BIN", "f3d").freeze

    # What F3D paints, spelled out on every render: the palette's ink on paper
    # (`Previews::Palette`). F3D reads its packaged desktop-viewer config before our flags, which
    # turns on a grid, an axis gizmo and a filename banner (it printed the job's tempfile path) on a
    # dark ground.
    #
    #   * `--color` is F3D's fallback colour: it applies only where the file names none, so a STEP
    #     keeps its own colours. Intended: the file's colours are information.
    #   * The `--flag=value` form is required. A boolean option takes its value only after `=`:
    #     `--grid false` is `--grid` (on) plus a second input file named "false".
    #   * Not `--no-config`: it also drops the per-format blocks that matter (`up: +Z`, the iso
    #     camera direction, the occt block's colouring), so a STEP renders grey from directly
    #     above. The config is kept; only what it paints is overridden.
    #
    # Changing anything here changes every F3D picture: bump THUMBNAIL_REVISION below.
    PNG_FLAGS = [
      "--background-color=#{Palette::PAPER}",
      "--color=#{Palette::MATERIAL}",
      "--grid=false",
      "--axis=false",
      "--filename=false",
      "--metadata=false"
    ].freeze

    # Which build of this renderer produced a stored thumbnail (§14h). Without a bump, a picture
    # already in the library is served forever whatever this file now draws.
    #
    #   1 -> (undeclared, `Enqueue::BASE_REVISION`) F3D's packaged look
    #   2 -> ink on paper: PNG_FLAGS
    THUMBNAIL_REVISION = 2

    # One number: `model_glb` is refused below, so `thumbnail` is the only kind this produces.
    def payload_revision(_kind) = THUMBNAIL_REVISION

    def available?
      out, status = Open3.capture2e(F3D, "--version")
      # Case-insensitive on purpose: F3D's version banner has no lowercase "f3d", so a literal
      # match would report a good binary as unavailable and every mesh as `unsupported`.
      status.success? && out.downcase.include?("f3d")
    rescue Errno::ENOENT, Errno::EACCES
      false
    end

    # kind: "thumbnail" → PNG. Returns { bytes:, content_type:, width:, height: }.
    #
    # `model_glb` is refused, and the refusal is the point. F3D's `--output` is a raster screenshot
    # whatever the extension says, so asking for a `.glb` would attach PNG bytes as a "ready"
    # model/gltf-binary, reachable through the v1 API's client-supplied `kind`.
    #
    # It raises GeneratePreviewJob::Unsupported, not RenderError: `failed` is re-enqueued on a
    # re-POST, so a client could re-request forever a preview that can never succeed.
    # `unsupported` is the deliberate, never-retried terminal state. The job's
    # `rescue Unsupported` precedes its `rescue StandardError` (generate_preview_job_test.rb).
    def render(mesh_bytes, size: 512, kind: "thumbnail", ext: nil)
      if kind == "model_glb"
        raise ::GeneratePreviewJob::Unsupported,
              "f3d cannot export GLB: --output renders a raster image (.glb is an input format only)"
      end

      png = to_output(mesh_bytes, ext:, out_ext: ".png", size:)
      { bytes: png.b, content_type: "image/png", width: size, height: size }
    end

    # Write the input to a tempfile (F3D dispatches on the input extension), render to a
    # tempfile output, read it back. `--output` runs F3D fully headless (offscreen).
    def to_output(mesh_bytes, ext:, out_ext:, size: 512)
      in_suffix = ext ? ".#{ext.to_s.delete_prefix('.').downcase}" : ".stl"
      Tempfile.create([ "f3d-in", in_suffix ]) do |fin|
        fin.binmode
        fin.write(mesh_bytes.b)
        fin.flush

        out_path = "#{fin.path}#{out_ext}"
        begin
          args = [ F3D, fin.path, "--output", out_path ]
          args += [ "--resolution", "#{size},#{size}", *PNG_FLAGS ] if out_ext == ".png"

          _stdout, stderr, status = Open3.capture3(*args)
          unless status.success? && File.exist?(out_path) && File.size?(out_path)
            raise RenderError, "f3d failed (#{status.exitstatus}): #{stderr.to_s[0, 300]}"
          end
          File.binread(out_path)
        ensure
          File.delete(out_path) if File.exist?(out_path)
        end
      end
    rescue Errno::ENOENT => e
      raise RenderError, "f3d not runnable: #{e.message}"
    end
  end
end
