require "tmpdir"

module Previews
  # A zipped Gerber export -> the board's top side as a thumbnail; any other zip -> `unsupported`.
  # Registering `zip` gives every zip in a library one bounded read and a preview row; a
  # non-board zip ends in the terminal `unsupported` state and is not read again until its content
  # changes. The job's MAX_PREVIEW_BYTES bounds the fetch.
  #
  # GerberArchive.listing_from decides which members are the board, so this renderer and the zip's
  # file page agree about the stack. Members are resolved through the listing's scrubbed names
  # and extracted under their basename only (tracespace identifies a layer by name), one
  # subdirectory per member, never under the member's own path: entry names are user data and may
  # say `../`.
  #
  # Bounded by MAX_MEMBERS layers and MAX_EXTRACTED_BYTES, both refused as Unsupported.
  #
  # The byte bound needs both of its checks. The declared sizes are checked first, off the central
  # directory, before anything inflates. But a declared size is the archive's claim and rubyzip's
  # inflater does not enforce it, so the actual read is capped too, per member against a running
  # total. The pre-check alone is no bound; the capped read alone would inflate up to the whole
  # budget for an archive that says up front it is too big.
  module GerberZip
    module_function

    EXTENSIONS = %w[zip].freeze
    MAX_MEMBERS = 64
    MAX_EXTRACTED_BYTES = 64 * 1024 * 1024

    # The same node + bundle question, asked once. A zip has no separate toolchain.
    def available? = Previews::Gerber.available?

    THUMBNAIL_REVISION = 1

    def payload_revision(_kind) = THUMBNAIL_REVISION

    # Rasterised through the layer renderer's own door (Gerber.rasterize): no hairline stylesheet,
    # and under the pipeline's limit, which a board needs more than a layer does.
    def render(bytes, size: 512)
      svg = svg_for(bytes)
      png = Previews::Gerber.rasterize(svg, size:)
      { bytes: png.b, content_type: "image/png", width: size, height: size }
    end

    def svg_for(bytes)
      listing = GerberArchive.listing_from(bytes) or
        raise ::GeneratePreviewJob::Unsupported, "not a Gerber export"
      zip = GerberArchive.open_zip(bytes) or
        raise ::GeneratePreviewJob::Unsupported, "not a readable zip"

      members = listing.stacked
      if members.size > MAX_MEMBERS
        raise ::GeneratePreviewJob::Unsupported,
              "#{members.size} layers is past MAX_MEMBERS (#{MAX_MEMBERS})"
      end

      # Resolved through the listing's own scrubbed names, never `zip.find_entry`: the listing's
      # names are UTF-8 scrubbed and `find_entry` matches the raw ASCII-8BIT name, so a non-ASCII
      # member would miss and the whole board would read `unsupported`. One place scrubs
      # (GerberArchive.entries_by_name) and both readers ask it.
      #
      # The nil arm stays: without it a stacked name with no entry is a NoMethodError 500.
      by_name = GerberArchive.entries_by_name(zip)
      entries = members.map do |name|
        by_name[name] or
          raise ::GeneratePreviewJob::Unsupported, "the archive does not hold #{name}"
      end

      declared = entries.sum { |entry| entry.size.to_i }
      if declared > MAX_EXTRACTED_BYTES
        raise ::GeneratePreviewJob::Unsupported,
              "declared #{declared} bytes is past the extraction bound (#{MAX_EXTRACTED_BYTES})"
      end

      Dir.mktmpdir("gerber-board") do |dir|
        written = 0
        paths = entries.each_with_index.map do |entry, i|
          sub = File.join(dir, i.to_s)
          Dir.mkdir(sub)
          # File.basename only, never File.join(dir, entry.name): a member named `../../x.gtl`
          # would be written outside the tempdir. The per-index subdirectory lets two folders'
          # same-named layers both keep the basename tracespace identifies the layer from.
          path = File.join(sub, File.basename(entry.name))
          # The bound that actually binds (see the header). A member that fits comes back at most
          # `remaining` bytes; one that does not comes back exactly one byte longer, so the
          # overrun is caught without holding more than the budget, before `binwrite`. `to_s`
          # because `read(n)` answers nil at EOF for an empty member.
          remaining = MAX_EXTRACTED_BYTES - written
          body = entry.get_input_stream.read(remaining + 1).to_s
          if body.bytesize > remaining
            raise ::GeneratePreviewJob::Unsupported,
                  "a member inflated past the extraction bound (#{MAX_EXTRACTED_BYTES})"
          end
          written += body.bytesize
          File.binwrite(path, body)
          path
        end
        Previews::Gerber.run_node("board", *paths)
      end
    end
  end
end
