require "open3"
require "tmpdir"

module Previews
  # A Gerber layer or an Excellon drill file -> SVG -> PNG thumbnail, rendered by tracespace under
  # node (tools/gerber-svg/render.mjs) and rasterised by SvgRasterizer. It is the same pinned
  # bundle the browser's viewer runs, so the tile and the viewer are one picture, and no Gerber
  # parser exists in Ruby. Exec'd as a subprocess; nothing links node into Rails.
  #
  # Every `pcb`-role extension except `.gbrjob`: a job file is JSON naming its siblings, and a
  # renderer is handed one file's bytes only. Derived from the one vocabulary, never a second list;
  # registry_test.rb pins it to FilesController::GERBER_EXTS.
  #
  # No hairline stylesheet: tracespace draws real trace widths.
  #
  # A box without node or the bundle degrades every Gerber to `unsupported`.
  module Gerber
    module_function

    RenderError = Class.new(StandardError)

    EXTENSIONS = (FileAttachment::ROLE_BY_EXT
                    .select { |_ext, role| role == "pcb" }.keys - %w[gbrjob]).freeze

    SCRIPT = Rails.root.join("tools/gerber-svg/render.mjs").freeze
    BUNDLE = Rails.root.join("tools/gerber-svg/tracespace.mjs").freeze

    def node_bin = ENV.fetch("NODE_BIN", "node")

    # Both halves, because either alone is a lie on a real box (a dev machine before
    # bin/build-tracespace, an image without node). Reporting available on one of those marks rows
    # `failed` instead of `unsupported`, and Enqueue retries `failed`.
    def available?
      return false unless BUNDLE.exist?

      _out, status = Open3.capture2e(node_bin, "--version")
      status.success?
    rescue Errno::ENOENT, Errno::EACCES
      false
    end

    THUMBNAIL_REVISION = 1

    def payload_revision(_kind) = THUMBNAIL_REVISION

    # `ext` names the file for tracespace (it identifies the layer from the name, never from the
    # bytes). A size x size PNG.
    def render(bytes, size: 512, ext: "gbr")
      svg = svg_for(bytes, ext:)
      { bytes: rasterize(svg, size:).b, content_type: "image/png", width: size, height: size }
    end

    # The one door from a tracespace render to a PNG, shared with GerberZip: no hairline
    # stylesheet, and the pipeline's time limit, because this SVG is built from decompressed
    # user-supplied geometry and is not a file the job capped (Previews::Subprocess).
    def rasterize(svg, size:)
      Previews::SvgRasterizer.to_png(svg, size:, stylesheet: nil, timeout: timeout_seconds)
    end

    # The SVG step on its own, so a test can assert geometry without decoding a PNG.
    def svg_for(bytes, ext:)
      Dir.mktmpdir("gerber-thumb") do |dir|
        path = File.join(dir, "layer.#{ext.to_s.downcase.delete_prefix('.')}")
        File.binwrite(path, bytes.b)
        run_node("layer", path)
      end
    end

    # The one door onto the subprocess, shared with GerberZip's `board` mode. stdout and stderr are
    # captured separately, never merged: stderr carries render.mjs's reasons and must not be spliced
    # into the SVG.
    #
    # Exit 4 is `Unsupported`, not a failure. A layer that plots nothing is ordinary (a board with
    # no bottom silkscreen exports an empty `.gbo`) and resvg refuses its zero viewBox. As a
    # RenderError it would be a `failed` row with an error badge, retried forever; `unsupported` is
    # the deliberate, never-retried terminal state.
    NOTHING_TO_DRAW = 4

    def run_node(mode, *paths)
      out, err, status = Subprocess.capture(node_bin, SCRIPT.to_s, mode, *paths,
                                            timeout: timeout_seconds, error: RenderError, name: "tracespace")
      if status.exitstatus == NOTHING_TO_DRAW
        raise ::GeneratePreviewJob::Unsupported, "this Gerber plots no geometry"
      end
      raise RenderError, "tracespace failed (#{status.exitstatus}): #{err.to_s[0, 300]}" unless status.success?
      raise RenderError, "tracespace produced no SVG" unless out.include?("<svg")

      out
    rescue Errno::ENOENT, Errno::EACCES => e
      raise RenderError, "node not runnable: #{e.message}"
    end

    # The limit each step of a Gerber render runs under: node, then resvg on node's output. Each
    # step gets the whole of it. A runaway guard, not a performance budget: too tight and slow but
    # valid boards become `failed` rows retried forever.
    #
    # Read at call time so one deployment (or test) can change it without a redeploy. A
    # non-positive value falls back to the default: `to_i` answers 0 for a typo, and a 0 s bound
    # would time out every render.
    TIMEOUT_SECONDS = 60

    def timeout_seconds
      configured = ENV.fetch("GERBER_RENDER_TIMEOUT", TIMEOUT_SECONDS).to_i
      configured.positive? ? configured : TIMEOUT_SECONDS
    end
  end
end
