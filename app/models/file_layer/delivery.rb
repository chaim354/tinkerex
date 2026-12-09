module FileLayer
  # How a backend hands a file's bytes to a browser. `#download` returns one of these and
  # FileDelivery#deliver_file consumes it without learning which backend it came from.
  #
  # Three variants because there are three mechanisms, each the only honest one for its backend:
  #
  #   Redirect(url)  -> s3. The store signs a URL and the browser fetches from it; Rails is never in
  #                     the data path (§15).
  #   SendFile(path) -> share. A mounted directory has nothing to presign, so Rails serves the file
  #                     (§14a's deliberate departure). It carries the path, not the bytes, so a 2 GB
  #                     file stays off the Rails heap.
  #   Stream(enum)   -> chunk_remote. A lazy enumerator of byte chunks: Rails never holds the whole
  #                     file.
  #
  # The disposition is not carried here on purpose. Each mechanism applies it somewhere different
  # (signed into the URL, passed to send_file, set as a header), so it goes in to #download and
  # comes out applied, rather than being a field every consumer must remember to re-apply.
  #
  # No guarantee travels with the type: anyone can construct a SendFile with any path. Only
  # `Share#download` may build one, because it resolves the path through #absolute_path. The
  # controller must never construct or validate one: one choke point, not two that drift.
  #
  # A Stream may also carry `size` and `slice`, together: `slice.call(first..last)` yields just
  # those bytes, so FileDelivery can answer an HTTP Range request (a `<video>` will not play
  # without ranges) without reading everything before them. Both nil means whole-file only. The
  # other variants need neither: a store answers ranges itself, and a path can be seeked.
  module Delivery
    Redirect = Data.define(:url)
    SendFile = Data.define(:path)
    Stream = Data.define(:enum, :size, :slice) do
      def initialize(enum:, size: nil, slice: nil) = super
    end
  end
end
