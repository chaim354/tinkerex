module FileLayer
  class S3
    # What `content_hash` and `content_token` mean for an S3 object (§14a's identity ladder). One
    # namespaced value answers two questions:
    #
    #   content_token -- a content-state token: previews key on it, so it must change iff the bytes
    #                    change. Opaque; it need not be a hash.
    #   content_hash  -- the move-pairing key: Library::Reconciler pairs a vanished path with a new
    #                    one by (content_hash, size), which is how a rename keeps its node_id and
    #                    attachments. It must be content-determined.
    #
    # An ETag answers the first always and the second only sometimes, hence the ladder. The prefix
    # says what the value is; never compare across prefixes or treat `etag:` as a content hash.
    #
    #   sha256:<b64>  rung 1  a FULL_OBJECT checksum. Content-determined.
    #   md5:<hex>     rung 2  a single-part ETag is the md5. Content-determined.
    #   etag:<raw>    rung 3  anything else. Not content-determined: a move degrades to
    #                         delete+create, a missed rename, never a wrong pairing.
    #
    # Total by construction, never nil: Reconciler's move planning silently drops a nil-hash
    # observation, so the object would never be indexed, and on S3 it would have no hash next scan
    # either.
    #
    # Never blank either: `etag: ` would be one identity shared by every such object, and equal
    # sizes would then pair strangers. A blank ETag raises BlankEtag; only `for_reported` maps that
    # to nil, for callers that hold a previous value. The observer uses `for`, so its raise refuses
    # the scan.
    #
    # The weak rung fails safe: a pairing needs an MD5 collision plus equal size, so errors are
    # missed moves, never two files fused into one identity.
    class ObjectIdentity
      # The store reported no usable ETag. An ArgumentError subclass so plain rescues still catch it.
      class BlankEtag < ArgumentError; end

      # A real single-part ETag is the MD5: exactly 32 hex digits, either case (`for` downcases).
      MD5_ETAG = /\A\h{32}\z/

      CONTENT_DETERMINED_PREFIXES = %w[ md5: sha256: ].freeze

      class << self
        # -> String, or nil when the store reported no usable ETag. For identities derived from a
        # PUT, COPY or HEAD response, where each caller decides what nil means: #move and
        # #restored_stat keep the previous value (the bytes already moved, and raising would strand
        # them), #store_identity skips its check, #write refuses. Rescues BlankEtag alone, so a bug
        # in the ladder still raises, and never tests blankness itself (that would be a second place
        # the quotes come off).
        def for_reported(etag:)
          self.for(etag:)
        rescue BlankEtag
          nil
        end

        # -> String, always. Never nil, never blank (see the class header).
        def for(etag:, checksum_sha256: nil, checksum_type: nil)
          tag = normalize_etag(etag)

          # Rung 1 requires the FULL_OBJECT type, not just a checksum: a COMPOSITE sha256 is a
          # checksum of checksums, not content-determined. Without the type, fall through.
          if checksum_type == "FULL_OBJECT" && checksum_sha256.present?
            return "sha256:#{checksum_sha256}"
          end

          # Rung 2: a single-part ETag is the md5 of the bytes. "Single-part" means 32 hex, not
          # merely "no -N suffix": S3-compatible stores may emit ETags in any shape, and labelling an
          # unknown string `md5:` would be a lie. Downcased because we compare against md5s we
          # compute (lowercase); otherwise the same bytes could get two identities.
          return "md5:#{tag.downcase}" if MD5_ETAG.match?(tag)

          # Rung 3: a sound state token, not an identity. Stored verbatim: it is opaque.
          "etag:#{tag}"
        end

        # Can `identity` pair a move? Advisory only: Library::S3Observer counts rung-3 objects to
        # warn an operator that their moves are not detectable. Unknown shapes (share's unprefixed
        # sha256 shares the column) answer false, which under-promises rather than over-promises.
        def content_determined?(identity)
          identity.to_s.start_with?(*CONTENT_DETERMINED_PREFIXES)
        end

        private

        # The one place the quotes come off. S3 quotes every ETag in list, head and put responses;
        # if quoted and unquoted forms coexisted, every object would look changed on every scan and
        # no rename would ever pair.
        def normalize_etag(etag)
          tag = etag.to_s.strip
          tag = tag.delete_prefix('"').delete_suffix('"')

          # A blank ETag raises rather than returning nil, which would silently un-index the object.
          # Blank after unquoting, not empty: `" "` must not mint `etag: `.
          if tag.blank?
            raise BlankEtag, "etag is required to derive an object identity (got #{etag.inspect})"
          end

          tag
        end
      end
    end
  end
end
