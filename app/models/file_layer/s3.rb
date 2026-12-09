module FileLayer
  # The user's own S3-compatible bucket as a library: no chunks and no versions, the object is the
  # truth. Current-state only, like Share (§14a).
  #
  # This file must stay `class S3`: with `app/models/file_layer/s3/` present, Zeitwerk would
  # otherwise make FileLayer::S3 an implicit module, and every `class S3` reopening it (in
  # object_identity.rb and the tests) would raise "S3 is not a class".
  class S3
    # Configured by LIBRARY_S3_* only; a share/s3 deployment sets no CHUNK_* (§14a). The knobs are
    # validated by LibraryBackendCheck.check! before this runs, which names every missing one at
    # once.
    def self.from_env(env = ENV)
      new(
        bucket:            env.fetch("LIBRARY_S3_BUCKET"),
        region:            env.fetch("LIBRARY_S3_REGION", "auto"),
        access_key_id:     env.fetch("LIBRARY_S3_ACCESS_KEY_ID"),
        secret_access_key: env.fetch("LIBRARY_S3_SECRET_ACCESS_KEY"),
        endpoint:          env["LIBRARY_S3_ENDPOINT"],
        prefix:            env["LIBRARY_S3_PREFIX"]
      )
    end

    attr_reader :bucket, :prefix, :client

    # `client:` is the test seam; production never passes it.
    #
    # Nothing here may touch the network: the factory runs at boot, and a boot that depends on a
    # third party turns a blip into a crash loop (§14a). Aws::S3::Client.new is lazy and presigning
    # is local HMAC.
    def initialize(bucket:, region:, access_key_id:, secret_access_key:, endpoint: nil,
                   prefix: nil, client: nil)
      @bucket = bucket
      # Normalized once, here: "models/" and "models" are the same intent, and letting both through
      # would make key-composing callers disagree. Blank means the whole bucket.
      @prefix = prefix.presence&.sub(%r{/+\z}, "").presence
      @client = client || build_client(region:, access_key_id:, secret_access_key:, endpoint:)
    end

    # The one backend where presignable is true and versioned is false, which is why the two must
    # never collapse into one (§14a). Not versioned: the user's own overwrite in the console destroys
    # the old bytes. Presignable: a bucket has a URL signer, so §15 survives here. Not syncable: no
    # changelog and no devices.
    def capabilities
      # Scannable: rclone, Cyberduck and the console all write to the bucket without telling us.
      # Port-writable alongside presignable is not a contradiction: presignable is about the URL a
      # browser reads from, port_writable about which door bytes come in (the UI posts to #write).
      # No local worktree: a flat keyspace has no directory to hand to git
      # (docs/reference/roads-not-taken.md).
      Capabilities.new(versioned: false, syncable: false, presignable: true, scannable: true,
                       port_writable: true, local_worktree: false)
    end

    # The origin every presigned URL from this adapter carries, for the CSP's `connect-src`: the
    # browser's own fetches of a Redirect (the 3D viewer, KiCanvas, Gerber) leave for the store.
    # Read from the SDK's resolved endpoint, not LIBRARY_S3_ENDPOINT, which is unset when the SDK
    # picks the regional AWS host. It is the URL's origin only because #build_client forces
    # path-style addressing. Memoised: a pure function of construction, not per-user state.
    def presigned_origin
      @presigned_origin ||= begin
        uri = URI(@client.config.endpoint.to_s)
        port = uri.port == uri.default_port ? "" : ":#{uri.port}"
        "#{uri.scheme}://#{uri.host}#{port}"
      end
    end

    # Answered from the node, never the bucket: a browse view stats every row, and asking S3 would
    # put a billed round trip behind each. `mtime` is already nanoseconds in the column.
    def stat(user, node_id:)
      file_info(live_node!(user, node_id))
    end

    # One query for the whole list and no bucket call; a missing node is an absent key, not a raise
    # (§14a).
    def stat_all(user, node_ids:)
      user.nodes.present.where(node_id: node_ids).to_h { |n| [ n.node_id, file_info(n) ] }
    end

    # What is in the trash: the objects we copied to the trash prefix. `storage_path: nil` is the
    # filter, the two-tombstone-kinds distinction (see Share#trashed): only a trash tombstone has
    # bytes `undelete` can find. Duplicated from Share rather than shared through a base class, so
    # neither backend's assumptions leak into the other; the read contract keeps them equal.
    def trashed(user)
      user.nodes.where(deleted: true, storage_path: nil).order(updated_at: :desc, name: :asc)
          .map do |n|
        TrashEntry.new(node_id: n.node_id, name: n.name, kind: n.kind,
                       size: n.size, deleted_at: n.updated_at)
      end
    end

    # The server-side read, for preview jobs and the like. Not the download path: #download hands
    # the user a signed URL, so the bytes never touch Rails (§15).
    def read(user, node_id:, content_token: nil)
      node = live_node!(user, node_id)

      # No history, so a token that is not the current content is gone. Raise rather than serve
      # current bytes: previews key on this token.
      if content_token.present? && content_token != node.content_hash
        raise NotFound, "content #{content_token.inspect} is not current (this library keeps no history)"
      end

      key = key_for(node)

      # A ranged GET of the cap plus one byte. The range is what bounds memory: `get_object` buffers
      # the whole body before returning, so checking `content_length` afterwards is too late. Plus
      # one, because exactly MAX_BYTES cannot tell "at the cap" from "truncated at the cap".
      resp = @client.get_object(bucket: @bucket, key:, range: "bytes=0-#{MAX_BYTES}")
      bytes = resp.body.read.to_s.b
      # NotFound for "too big" is a known wart shared with every backend (the port has no name for
      # terminal-but-present); a different answer here would make backends disagree.
      raise NotFound, "file exceeds #{MAX_BYTES} bytes" if bytes.bytesize > MAX_BYTES
      bytes
    rescue ::Aws::S3::Errors::NoSuchKey, ::Aws::S3::Errors::NotFound => e
      # The only terminal branch, and it asks a second question first. A wrong bucket, a mistyped
      # prefix or lost credentials makes every object 404 at once; when the whole library seems gone,
      # answer retryable, as Share does for an unmounted NAS. The probe is one billed list, on the
      # error path only.
      unless library_present?
        raise FetchError, "#{node_id.inspect}: #{e.class} and the library prefix looks empty"
      end
      # The library is there and this one object is not. Genuinely gone: terminal.
      raise NotFound, "#{node_id.inspect}: #{e.class}"
    rescue ::Aws::S3::Errors::ServiceError, ::Seahorse::Client::NetworkingError => e
      # Everything else is transient: AccessDenied, a 5xx, a timeout. None means "this file is gone",
      # and NotFound would burn a healthy object's preview to a permanent "failed".
      #
      # Fail safe rather than enumerate, and do not narrow this to a list of expected errors: any
      # S3-compatible store may emit codes AWS never will, so the default must be retryable.
      #
      # e.class is in the message because the SDK's message does not name the code.
      raise FetchError, "#{node_id.inspect}: #{e.class} (#{e.message})"
    end

    # Hands the browser a signed URL, so the bytes never touch Rails (§15). No network and no
    # bytes: presigning is local HMAC.
    #
    # The disposition and content type are signed into the URL, because a redirect bypasses every
    # header the controller would set (the forced attachment for SVG and HTML, nosniff), and the same
    # button must behave the same on every backend. SigV4 signs the query string, so editing
    # `attachment` to `inline` in the URL invalidates it.
    #
    # The controller owns the policy (which types may render inline), this owns the mechanism. A nil
    # content_type means "serve the object's own type".
    #
    # `disposition:` is required, with no default: ContentDisposition.format(disposition: nil)
    # yields a header with no type, which browsers treat as inline, so a forgotten disposition would
    # silently render SVGs inline on this backend only (§14a).
    def download(user, node_id:, disposition:, content_type: nil)
      # key_for is the escape guard: a presigned URL for an escaped key would be a signed grant to
      # read outside the library prefix.
      node = live_node!(user, node_id)
      params = {
        bucket: @bucket, key: key_for(node), expires_in: DOWNLOAD_EXPIRES_IN,
        response_content_disposition:
          ActionDispatch::Http::ContentDisposition.format(disposition:, filename: node.name)
      }
      params[:response_content_type] = content_type if content_type.present?
      Delivery::Redirect.new(url: presigner.presigned_url(:get_object, **params))
    end

    # Stores new bytes at `name` under `parent_node_id` and indexes them, the mirror of Share#write.
    #
    # No temp-and-rename, on purpose; do not "restore" it from Share (§14a). Share renames because
    # a half-written file is visible to a scan; put_object is atomic, so a temp key would only add a
    # second, unobservable ghost.
    #
    # No transaction: the put cannot be rolled back. If the row fails, the next scan indexes the
    # object.
    #
    # Cost: up to two HEADs for the clobber check (`key`, then `key/`; a replace skips both), the
    # PUT, and a HEAD for the mtime; one more HEAD when a replace passes `expect_token:`.
    #
    # `replace:` and `expect_token:` mean what they mean on Share#write: the opt-in overwrite must
    # reuse the existing node, and the token is checked against the store. One HEAD per save a user
    # clicked is affordable where a HEAD per object per scan is not.
    def write(user, parent_node_id: nil, name: nil, io: nil, replace: false, expect_token: nil)
      leaf!(name)
      rel = join_rel(parent_dir_rel!(user, parent_node_id), name)
      observable!(rel)
      key = key_for_rel(rel)
      existing = (user.nodes.present.find_by(storage_path: rel, kind: "file") if replace)
      # Read before the clobber check, so reading up to 256 MB does not widen the race between the
      # HEAD and the PUT.
      bytes = read_capped!(io)

      begin
        # Refuse an occupied destination: on a current-state backend a clobber destroys the user's
        # file for good. It is a check, not a lock (§14a): head-then-put is TOCTOU and S3 has no
        # portable conditional put, but it stops the ordinary case of re-uploading an existing name.
        # It asks both the bucket and the catalog; see destination_vacant!.
        destination_vacant!(user, rel, key, kind: "file", replace:)
        # Is it still the content the caller named? Inside the rescue on purpose: a HEAD that fails
        # for a transport reason is FetchError, while StaleContent propagates.
        stale_content!(rel, key, expect_token) if replace && expect_token.present?

        put = @client.put_object(bucket: @bucket, key:, body: bytes)
        # The only source of the object's mtime: put_object's response has no last_modified, and
        # Time.now is no substitute, because the next scan compares against what the store reports.
        head = @client.head_object(bucket: @bucket, key:)
      rescue ::Aws::S3::Errors::ServiceError, ::Seahorse::Client::NetworkingError => e
        # A failed write is transient, never NotFound: an unreachable store does not mean the file
        # is gone.
        raise FetchError, "#{rel.inspect}: #{e.class} (#{e.message})"
      end

      # Through ObjectIdentity, the same ladder the observer climbs, never the raw ETag: a quoted
      # and an unquoted form would give one object two identities.
      #
      # A PUT with no usable ETag is refused (FetchError) before any row is written, since there is
      # no previous value to keep. The bytes are left for the next scan.
      identity = ObjectIdentity.for_reported(etag: put.etag) ||
                 raise(FetchError, "#{rel.inspect}: the store answered the write with no usable " \
                                   "ETag (#{put.etag.inspect}); the object is left for the next scan")
      # And the date, refused for the same reason (#head_mtime!).
      mtime = head_mtime!(rel, head)

      # Index only after the put lands: a node over bytes that never arrived browses fine and 404s
      # forever, where a loud failed upload can be retried.
      attrs = { size: bytes.bytesize, mtime:, content_hash: identity }
      node =
        if existing
          # Update, so node_id survives. A replace resolves to the same rel, so only content moves.
          existing.update!(**attrs)
          existing
        else
          user.nodes.create!(node_id: SecureRandom.uuid, name:, kind: "file", deleted: false,
                             storage_path: rel, parent_node_id:, **attrs)
        end
      stat(user, node_id: node.node_id)
    end

    # Port-writable, so the presigned two-phase flow does not apply; see Share's identical pair.
    # Its own constant rather than Share's, since the two classes share no ancestor.
    TWO_PHASE_MSG = "#{name} is port_writable -- uploads go through #write (bytes arrive in one " \
                    "request), not the sync engine's two-phase presigned flow".freeze

    def begin_upload(_user, name: nil, size: nil, manifest: nil, parent_node_id: nil,
                     node_id: nil, base_version_id: nil, mtime: nil, mode: nil)
      raise NotImplementedError, TWO_PHASE_MSG
    end

    def finalize_upload(_user, commit_id: nil, verify: true)
      raise NotImplementedError, TWO_PHASE_MSG
    end

    # Creates one directory under `parent_node_id`: a zero-byte marker object `<key>/` (the shape
    # the console mints) plus a dir node. The marker is what lets an empty folder survive a scan.
    # Uses write's guards. Idempotent: an existing live dir is returned.
    def mkdir(user, parent_node_id: nil, name: nil)
      leaf!(name)
      rel = join_rel(parent_dir_rel!(user, parent_node_id), name)
      observable!(rel)
      existing = user.nodes.present.find_by(kind: "dir", storage_path: rel)
      return stat(user, node_id: existing.node_id) if existing

      key = key_for_rel(rel)
      marker = "#{key}/"
      begin
        # Strictly after the idempotence short-circuit, so a repeat mkdir keeps returning the same
        # node. What is left to catch is a file (node or object) at this exact rel.
        destination_vacant!(user, rel, key, kind: "dir")
        @client.put_object(bucket: @bucket, key: marker, body: "")
        head = @client.head_object(bucket: @bucket, key: marker)
      rescue ::Aws::S3::Errors::ServiceError, ::Seahorse::Client::NetworkingError => e
        raise FetchError, "#{rel.inspect}: #{e.class} (#{e.message})"
      end
      # A HEAD without a date is not a refusal here, unlike #write's: the scan records every folder
      # with mtime nil, so this writes the same nil.
      mtime = head.last_modified && nanos(head.last_modified)
      node = user.nodes.create!(
        node_id: SecureRandom.uuid, name:, kind: "dir", deleted: false,
        storage_path: rel, parent_node_id:, mtime:
      )
      stat(user, node_id: node.node_id)
    end

    # Copies the node's objects into its trash entry and tombstones it, with everything live beneath
    # it when it is a folder. A file is the walk of one.
    #
    # The order is the whole point (§14a's landmine): copy, then delete, then tombstone last.
    # Tombstone before the delete and a failed delete leaves the object live at its key with no
    # tombstone at that path (storage_path is NULLed), so the next scan mints a new node_id and
    # silently orphans every attachment. Delete before the tombstone and a failed delete leaves a
    # consistent, retryable state. An S3 delete of a missing key succeeds, but that does not matter:
    # the ordering only relies on an error meaning the key may still be live.
    #
    # No transaction: a copy and a delete cannot be rolled back, so a rollback would leave rows live
    # over bytes in `.trash`. S3 has no rename and no multi-key transaction; ordering is all there
    # is. A failure at any stage leaves the catalog untouched, with at worst orphaned copies in
    # `.trash` that the next attempt overwrites.
    #
    # The entry has Share's shape, `.trash/<root id>/<root name>/<path beneath>` (#entry_key), with
    # the path built from names along the parent edge (#entry_rels), never from storage_path.
    #
    # The cap refuses rather than half-completing: each object costs a copy plus a delete, and a
    # large folder would exhaust the request first. Do not lift it by raising the number; a
    # background job would have to decide what the catalog says while it runs.
    DIR_DELETE_MAX_OBJECTS = 500

    def delete(user, node_id: nil)
      node = live_node!(user, node_id)
      # The root must have a key, as Share's `absolute_path` insists: a pathless live row has nothing
      # to move.
      key_for(node)
      ids = FileLayer::Subtree.node_ids(user, node.node_id)
      # Live rows only. A scan tombstone keeps its storage_path while its object is gone, so copying
      # it would fail every attempt and the folder could never be deleted. A live row with no path
      # has no key to move but is still tombstoned. Captured once, here; phase 3 tombstones exactly
      # this set.
      live = user.nodes.present.where(node_id: ids).to_a
      members = live.select { |n| n.storage_path.present? }
      files = members.select(&:file?)

      if files.size > DIR_DELETE_MAX_OBJECTS
        raise UnsupportedOperation,
              "#{node.node_id.inspect} holds #{files.size} files, over this deployment's " \
              "#{DIR_DELETE_MAX_OBJECTS}-object limit for a folder delete — each one costs a copy " \
              "and a delete here. Remove some of its contents first."
      end
      # copy_object's 5 GiB ceiling, asked of every member before anything moves.
      files.each { |f| copyable_size!(f) }

      rels = entry_rels(user, node, ids)
      # Every copy carries the row's identity as copy_source_if_match (#etag_precondition), so an
      # object overwritten since the scan refuses the copy (FetchError, nothing moved) rather than
      # being trashed with bytes nobody indexed.
      moves = files.map do |f|
        [ key_for(f), entry_key(node, rels.fetch(f.node_id)), etag_precondition(f.content_hash) ]
      end
      # Each folder's marker must go too: one left behind brings the folder back, empty, under a new
      # node_id. Deepest first (longest entry key), so phase 2 empties each folder before its marker.
      markers = members.select(&:dir?)
                       .map { |d| [ "#{key_for(d)}/", "#{entry_key(node, rels.fetch(d.node_id))}/" ] }
                       .sort_by { |_, dest| -dest.length }

      begin
        # Phase 0: which markers exist, asked by HEAD, never inferred from a failed copy (stores
        # disagree on the error).
        markers.select! { |src, _| object_exists?(src) }
        # Phase 1: every copy, nothing destroyed yet.
        moves.each { |src, dest, if_match| copy!(src, dest, if_match:) }
        # A marker is put afresh, never copied: SeaweedFS refuses a copy whose source is a directory
        # marker, which would make every such folder undeletable there.
        markers.each { |_, dest| @client.put_object(bucket: @bucket, key: dest, body: "") }
        # Phase 2: every source, files then markers deepest first, so each folder is empty when its
        # marker goes. A failure here leaves some sources deleted and the catalog live; a retry
        # completes once a scan has tombstoned the missing files. Those are not restorable, an
        # accepted residual of a store failing between two requests.
        (moves + markers).each { |src, _| @client.delete_object(bucket: @bucket, key: src) }
      rescue ::Aws::S3::Errors::ServiceError, ::Seahorse::Client::NetworkingError => e
        # Every failure is FetchError and nothing is tombstoned (fail safe, as in #read).
        raise FetchError, "#{node.node_id.inspect}: #{e.class} (#{e.message})"
      end

      # Phase 3: the catalog, only once the bucket agrees, in one `update_all` so a subtree is never
      # partly live. The same columns and reasons as Share#delete: `deleted` stays out of the
      # mass-deletion guard, `storage_path: nil` stops revive-by-path, `trash_root_node_id` records
      # the entry.
      #
      # Only the rows live before phase 1, never a re-read of `present`: a scan landing mid-delete
      # would scan-tombstone moved members, and a re-read would leave them out of the trash.
      user.nodes.where(node_id: live.map(&:node_id)).update_all(deleted: true, storage_path: nil,
                                                                trash_root_node_id: node.node_id,
                                                                updated_at: Time.current)
      nil
    end

    # Renames and/or re-parents a file, keeping its node_id. S3 has no rename, so this is copy,
    # delete, then update the row last. A failure between copy and delete self-heals: both keys
    # exist and the next scan pairs them by (content_hash, size).
    #
    # `new_parent_node_id: nil` means the root, so a caller renaming in place must pass the current
    # parent_node_id.
    #
    # A move gives the file a fresh modification date (a copy is a new object, and S3 cannot set
    # Last-Modified). Inherent and harmless; not a bug.
    def move(user, node_id: nil, new_parent_node_id: nil, new_name: nil)
      leaf!(new_name)
      node = live_node!(user, node_id)
      movable_file!(node)
      copyable_size!(node)
      src_key = key_for(node)
      rel = join_rel(parent_dir_rel!(user, new_parent_node_id), new_name)
      observable!(rel)
      dest_key = key_for_rel(rel)

      # A no-op move (same folder, same name) must never reach copy-then-delete below: with
      # dest_key == src_key it would delete the object's only copy. It must stay legal on every
      # backend, so it just records the unchanged row.
      if dest_key == src_key
        node.update!(storage_path: rel, name: new_name, parent_node_id: new_parent_node_id)
        return stat(user, node_id: node.node_id)
      end

      begin
        # Refuse rather than replace, checked before copying: a check, not a lock, as in #write.
        # Both namespaces (destination_vacant!): a bucket-only check would let a move onto a
        # folder's name copy, delete the source, then fail on the row, orphaning the bytes.
        destination_vacant!(user, rel, dest_key, kind: "file")

        copied = copy!(src_key, dest_key, if_match: etag_precondition(node.content_hash))
        @client.delete_object(bucket: @bucket, key: src_key)
      rescue ::Aws::S3::Errors::ServiceError, ::Seahorse::Client::NetworkingError => e
        raise FetchError, "#{node_id.inspect}: #{e.class} (#{e.message})"
      end

      # The copy's ETag, not the source's: a store re-tags a copy whenever the source ETag was not
      # md5(bytes) (multipart, SSE-KMS), and a row naming an ETag no object has would fail the next
      # copy_source_if_match until a scan repaired it. Taken from the response we hold, never a
      # billed HEAD. On a re-tagging store the moved file's thumbnail re-renders once; accepted.
      #
      # A blank answer keeps the previous value, and that is load-bearing: by this line the source
      # is already deleted, so raising BlankEtag (not a ServiceError) would orphan the bytes. Hence
      # `for_reported`, never a `present?` test (quoted-empty `""` passes one and still raises).
      #
      # The copy's date likewise, so the next scan does not see the row as changed. Presence-guarded
      # for the same reason: nanos(nil) raises, after the delete.
      attrs = { storage_path: rel, name: new_name, parent_node_id: new_parent_node_id }
      result = copied&.copy_object_result
      identity = ObjectIdentity.for_reported(etag: result&.etag)
      attrs[:content_hash] = identity if identity
      attrs[:mtime] = nanos(result.last_modified) if result&.last_modified

      node.update!(**attrs)
      stat(user, node_id: node.node_id)
    end

    # Copies the bytes back out of `.trash` and revives the node. A port verb of its own, not "a
    # move back": `move` resolves its source through storage_path, which `delete` NULLed.
    #
    # Order: copy, revive, then sweep the trash copy best-effort and last (§14a). Deleting the trash
    # copy before the revive would, on failure, leave the bytes at their key with the node still
    # trashed, and the next scan would mint a new node_id and orphan every attachment. The sweep
    # never raises: by then the file is back, and a leftover is the purge job's.
    #
    # As on Share, a scan landing between copy and revive raises RecordNotUnique; accepted, since
    # every ordering that closes it opens a worse one.
    #
    # A folder comes back whole, from its entry as `delete` wrote it. Which rows come back is what
    # `trash_root_node_id` recorded (FileLayer::TrashMembership), never inferred from which keys
    # exist; the keys only say whether a member's bytes came back.
    def undelete(user, node_id: nil)
      # Not live_node!: this operates on a tombstone. `deleted: true` makes undeleting a live node a
      # clean NotFound.
      node = user.nodes.find_by(node_id:, deleted: true) ||
             raise(NotFound, "node #{node_id.inspect} is not in the trash")

      # Whether this row may be restored, or the refusal, as on Share (FileLayer::TrashMembership).
      # Before the bytes check, which would wrongly answer "purged" for a row that went in with its
      # folder.
      FileLayer::TrashMembership.restorable!(user, node)

      # Rebuilt from parent + name, because delete released storage_path. live: false, see
      # parent_dir_rel!.
      rel = join_rel(parent_dir_rel!(user, node.parent_node_id, live: false), node.name)
      observable!(rel)
      dest_key = key_for_rel(rel)
      # The root and every member, top-down, each with its path beneath the root, built the way
      # #entry_rels built the delete's keys.
      walk = [ [ node, nil ] ] + FileLayer::TrashMembership.members(user, node)

      begin
        # Phase 0: what is in the entry, asked by HEAD, never inferred from a failed copy. A file's
        # bytes are its object; a folder's are its marker, if it had one.
        files = walk.select { |row, beneath| row.file? && object_exists?(entry_key(node, beneath)) }
        markers = walk.select { |row, beneath| row.dir? && object_exists?("#{entry_key(node, beneath)}/") }
        if files.empty? && markers.empty?
          # Ask what #read asks before the terminal NotFound: a credentials outage or a wrong prefix
          # makes every object 404 at once, and must not tell the user their file is lost.
          unless library_present?
            raise FetchError, "#{node_id.inspect}: the trashed bytes are missing and the library " \
                              "prefix looks empty"
          end
          # The library is there and the entry is not: purged, or a member its folder's restore could
          # not bring back. Terminal.
          raise NotFound, "#{node_id.inspect}: its trashed bytes are gone (purged?)"
        end

        restore_vacant!(user, node, rel, dest_key)
        # Phase 1: every byte back at its key, or none (#copy_back!).
        copy_back!(node, rel, files, markers)
      rescue ::Aws::S3::Errors::ServiceError, ::Seahorse::Client::NetworkingError => e
        raise FetchError, "#{node_id.inspect}: #{e.class} (#{e.message})"
      end

      # Phase 2: the catalog, top-down (a child's path is its parent's plus its name), reviving only
      # rows whose bytes came back: a file its object, a folder its marker or anything beneath it (a
      # synthesized folder has no marker). A member left behind stays in the trash, never live over
      # nothing, and is re-rooted by TrashMembership.release! in `ensure`, once the root is back.
      # Mirrors Share#revive_members!.
      copied = (files + markers).map { |row, _| row.node_id }.to_set
      beneath_back = (files + markers).filter_map(&:last)
      revived = Set.new
      begin
        walk.each do |row, beneath|
          came_back = beneath.nil? || copied.include?(row.node_id) ||
                      (row.dir? && beneath_back.any? { |b| b.start_with?("#{beneath}/") })
          next unless came_back

          path = beneath_rel(rel, beneath)
          # Re-stat each file at its destination: mtime/size/identity are what the next scan
          # compares. #restored_stat never raises.
          stats = row.file? ? restored_stat(key_for_rel(path)) : {}
          row.update!(deleted: false, storage_path: path, trash_root_node_id: nil, **stats)
          revived << row.node_id
        end
      ensure
        FileLayer::TrashMembership.release!(user, walk.drop(1), revived) if revived.include?(node.node_id)
      end
      # Phase 3: the entry's own copies, best-effort and last; a leftover is the purge job's.
      discard_objects(files.map { |_, beneath| entry_key(node, beneath) } +
                      markers.map { |_, beneath| "#{entry_key(node, beneath)}/" })
      stat(user, node_id: node.node_id)
    end

    # nil prefix means the whole bucket. The trailing slash keeps the prefix a directory boundary:
    # without it, "cad" would also match "cadence/...". Public so Library::S3Observer lists exactly
    # the keyspace this adapter addresses, rather than composing a second copy of this rule.
    def listing_prefix = @prefix && "#{@prefix}/"

    private

    # How long a download URL stays good: long enough for a big file over a slow link, short enough
    # that a URL pasted into a chat is not a lasting grant.
    DOWNLOAD_EXPIRES_IN = 3600

    # Built lazily: `aws-sdk-s3` is `require: false`, and building this in the constructor would
    # load the gem even when a test injects `client:`. Local HMAC, no network.
    def presigner
      @presigner ||= begin
        require "aws-sdk-s3"
        ::Aws::S3::Presigner.new(client: @client)
      end
    end

    # 5 GiB, `copy_object`'s hard cap; delete and move are both copy-then-delete, so neither can run
    # above it. Multipart copy is deliberately not used: it would put a multi-request state machine
    # behind a UI verb.
    #
    # Checked against node.size before the request, not by rescuing a named error: the SDK mints
    # error classes on demand and S3-compatible stores may answer with any code. Whatever the store
    # does say lands in the rescues as FetchError with nothing tombstoned.
    COPY_MAX_BYTES = 5 * 1024**3

    # The one entry shape, `.trash/<root id>/<root name>[/<path beneath>]`, Share's layout as key
    # prefixes; folder markers sit beneath as `<path>/`. `delete` writes it and `undelete` reads it
    # through this one method, so the shapes cannot drift.
    #
    # Through key_for_rel so the escape guard covers a poisoned name; not through observable!, which
    # refuses `.trash` as a user's write destination, and this key is its one legitimate exception.
    # TRASH_PREFIX, never a second ".trash" literal (see Share#trash_dir).
    def entry_key(root, rel = nil)
      key_for_rel([ Library::Scanner::TRASH_PREFIX, root.node_id, root.name, rel ].compact.join("/"))
    end

    # A restore's destination, asked before any byte moves. For a folder, also the whole prefix: a
    # HEAD cannot see a folder held only as keys beneath it, and restoring into one would merge the
    # entry into somebody else's files. A check, not a lock, as in #destination_vacant!.
    def restore_vacant!(user, node, rel, key)
      destination_vacant!(user, rel, key, kind: "file")
      return unless node.dir?
      return if @client.list_objects_v2(bucket: @bucket, prefix: "#{key}/", max_keys: 1).contents.empty?

      raise UnsupportedOperation, "#{rel.inspect} already exists"
    end

    # Phase 1 of a restore: every file copied back and every marker put afresh, or none of them. A
    # partial copy would leave an unclaimed key with its row still in the trash, which the next scan
    # indexes under a new node_id (§14a's landmine), so everything written is deleted again before
    # the error goes up.
    #
    # No if_match here: the trashed bytes are our own copies, and a row's content_hash names the
    # object at its original key, which a store may have re-tagged.
    def copy_back!(root, rel, files, markers)
      written = []
      files.each do |_, beneath|
        dest = key_for_rel(beneath_rel(rel, beneath))
        copy!(entry_key(root, beneath), dest)
        written << dest
      end
      markers.each do |_, beneath|
        dest = "#{key_for_rel(beneath_rel(rel, beneath))}/"
        @client.put_object(bucket: @bucket, key: dest, body: "")
        written << dest
      end
    rescue ::Aws::S3::Errors::ServiceError, ::Seahorse::Client::NetworkingError
      discard_objects(written)
      raise
    end

    # Deletes each key best-effort, files before markers and markers deepest first (as in the
    # delete's phase 2). For places that must not raise.
    def discard_objects(keys)
      keys.sort_by { |k| k.end_with?("/") ? [ 1, -k.length ] : [ 0, 0 ] }.each { |k| sweep_trash(k) }
    end

    # Each row's path beneath `root`, from names along the parent edge; the root's own is nil. Never
    # from storage_path, which the delete NULLs. Tombstones included (a live row beneath a tombstoned
    # folder still needs a place); `rels.key?` stops a cycle.
    def entry_rels(user, root, ids)
      by_parent = user.nodes.where(node_id: ids).group_by(&:parent_node_id)
      rels = { root.node_id => nil }
      queue = [ root.node_id ]
      until queue.empty?
        parent_id = queue.shift
        Array(by_parent[parent_id]).each do |child|
          next if rels.key?(child.node_id)

          rels[child.node_id] = join_rel(rels[parent_id], child.name)
          queue << child.node_id
        end
      end
      rels
    end

    # copy_object, with the encoding that separates a working delete from silent data loss
    # (#copy_source).
    def copy!(src_key, dest_key, if_match: nil)
      params = { bucket: @bucket, key: dest_key, copy_source: copy_source(src_key) }
      # Omitted rather than nil: the SDK serializes an explicit nil.
      params[:copy_source_if_match] = if_match if if_match
      @client.copy_object(**params)
    end

    # "<bucket>/<key>", URL-encoded by us: aws-sdk-s3 sends copy_source verbatim. The suite asserts
    # this at the wire, because a fake can share the code's mistake (§14e).
    #
    # Never CGI.escape: it is form encoding, turning a space into "+", which S3 reads as a literal
    # plus. The copy would read the wrong key while the delete removed the right one, and a file
    # with a space in its name would be gone for good.
    #
    # Per segment, joined on "/", because url_encode also escapes "/". split("/", -1) keeps a
    # trailing slash.
    def copy_source(key)
      "#{@bucket}/#{key.split('/', -1).map { |s| ERB::Util.url_encode(s) }.join('/')}"
    end

    # The node's identity as an ETag precondition, or nil when it is not one. If the object changed
    # since the scan, copy_source_if_match makes the copy refuse rather than trash bytes nobody
    # indexed. Best-effort: a store that ignores the header behaves as before.
    #
    #   md5:<hex>, etag:<raw> -> the ETag. Match it.
    #   sha256:<b64>          -> a checksum, not an ETag; sending it would refuse every delete and
    #                            move of that object forever. Send nothing.
    #
    # Never HEAD for a fresh ETag instead: the window worth guarding is scan-to-delete, and an ETag
    # read just before the copy would match an overwrite that landed an hour ago.
    #
    # Quoted, the form S3 emits and compares against: a wire value, not an identity.
    def etag_precondition(identity)
      case identity.to_s
      when /\Amd5:(.+)\z/, /\Aetag:(.+)\z/ then %Q("#{Regexp.last_match(1)}")
      end
    end

    # Moving a directory is refused here, unlike Share (§14a): there is no directory and no rename.
    # A dir node's key does not exist, so a copy would 404 into a FetchError that says "retry"
    # forever; and rewriting only the dir node's path is silent corruption, since the children's
    # keys stay put and the next scan re-synthesizes the old folder. We decline to originate the
    # operation; a rename done in the console is still paired back by the observer.
    def movable_file!(node)
      return if node.file?
      # UnsupportedOperation, not NotImplementedError: the request is wrong (422), not the
      # deployment (501).
      raise UnsupportedOperation,
            "#{node.node_id.inspect} is a #{node.kind}: this library moves files only, one at a " \
            "time, never a whole folder"
    end

    # copy_object's cap, refused before any request (see COPY_MAX_BYTES). UnsupportedOperation:
    # FetchError would say "retry" for something that can never succeed, and NotFound would be a
    # lie. node.size may be stale; the store's own refusal is the backstop, as FetchError with
    # nothing tombstoned.
    def copyable_size!(node)
      return if node.size.to_i <= COPY_MAX_BYTES
      raise UnsupportedOperation,
            "#{node.node_id.inspect} is #{node.size} bytes: over the 5 GiB this library can move " \
            "or delete in one step. Refusing rather than half-deleting it."
    end

    # The restored object's own size, mtime and identity, from a HEAD of the destination, so the next
    # scan skips it. Best-effort: the restore has already succeeded, and the scan corrects the rest.
    #
    # The identity matters as much as the others: a store re-tags a copy whenever the source ETag
    # was not md5(bytes), and a row naming the original key's ETag would fail the next
    # copy_source_if_match.
    #
    # A blank or missing answer keeps the previous value, as in #move: the bytes are already back, so
    # nothing a store answers may make this raise.
    def restored_stat(key)
      head = @client.head_object(bucket: @bucket, key:)
      attrs = { size: head.content_length }
      attrs[:mtime] = nanos(head.last_modified) if head.last_modified
      identity = ObjectIdentity.for_reported(etag: head.etag)
      attrs[:content_hash] = identity if identity
      attrs
    rescue ::Aws::S3::Errors::ServiceError, ::Seahorse::Client::NetworkingError
      {}
    end

    # Drops a trash copy once the node is live again. Best-effort by design: raising would fail a
    # restore that worked, and the retry would get "not in the trash". A leftover is the purge job's.
    def sweep_trash(key)
      @client.delete_object(bucket: @bucket, key:)
    rescue ::Aws::S3::Errors::ServiceError, ::Seahorse::Client::NetworkingError
      nil
    end

    # Is this destination free? Asked of both the catalog and the bucket by every mutating verb,
    # because neither sees everything. The catalog's unique index on (user, storage_path) is
    # kind-agnostic and surfaces as a raw RecordNotUnique; an exact-key HEAD cannot see a directory
    # at `<key>/`. And the catalog cannot see an object not yet indexed. Still a check, not a lock.
    #
    # `.present`, never unscoped: a scan tombstone keeps its storage_path, and blocking on it would
    # refuse every re-upload over a file the scan tombstoned.
    #
    # `kind:` is required: for a file destination a dir marker at `<key>/` is a collision; for mkdir
    # it is not, or creating a folder over an unindexed prefix would be impossible.
    #
    # A HEAD failing for another reason (AccessDenied, a 5xx) must not read as vacant and clobber;
    # object_exists? lets it through to the caller's rescue. The answer is UnsupportedOperation,
    # never NotFound or FetchError (§14a).
    #
    # Accepted residual: an unindexed folder held only as keys beneath `<key>/`, with no marker, is
    # invisible to a HEAD until the next scan; closing that would cost a LIST per write.
    def destination_vacant!(user, rel, key, kind:, replace: false)
      occupant = user.nodes.present.find_by(storage_path: rel)
      # A replace waives only the file at this rel (and its key). A dir node is never the file the
      # caller confirmed replacing.
      return if replace && (occupant.nil? || occupant.kind == "file")

      taken = occupant.present? || object_exists?(key) ||
              (kind == "file" && object_exists?("#{key}/"))
      raise UnsupportedOperation, "#{rel.inspect} already exists" if taken
    end

    # Does an object live at this key? NotFound and NoSuchKey mean vacant (stores differ). Every
    # other error propagates: an AccessDenied read as vacant would let a credentials blip overwrite
    # the user's file.
    def object_exists?(key)
      @client.head_object(bucket: @bucket, key:)
      true
    rescue ::Aws::S3::Errors::NotFound, ::Aws::S3::Errors::NoSuchKey
      false
    end

    # Is the object still the one the caller named? Share#write's check, in this store's terms.
    #
    # The ETag alone, never the checksum rungs: every stored token was minted from an ETag, so a
    # store answering FULL_OBJECT would hand back `sha256:` against a stored `md5:` and refuse
    # every save forever.
    #
    # A missing object is stale when a token was named: silently recreating it is the deletion half
    # of the race. A blank ETag skips the check (through `for_reported`, never a blankness test)
    # rather than making every save on that store a permanent conflict.
    def stale_content!(rel, key, expect_token)
      current = store_identity(key)
      raise StaleContent, "#{rel.inspect} is gone since it was read" if current == :missing
      return if current.nil? || current == expect_token
      raise StaleContent, "#{rel.inspect} changed since it was read"
    end

    def store_identity(key)
      ObjectIdentity.for_reported(etag: @client.head_object(bucket: @bucket, key:).etag)
    rescue ::Aws::S3::Errors::NotFound, ::Aws::S3::Errors::NoSuchKey
      :missing
    end

    # prefix + storage_path, and the guard that makes that concatenation safe.
    #
    # Reject, never normalize (§14a): unlike Share's Pathname, expand_path here would turn "a/../b"
    # into a valid key and silently read the wrong object. We sign path-style URLs, so a ".."
    # segment lands in the URL path, where any normalizing proxy resolves it out of our bucket. A
    # leading "/" is named separately. Per segment, not substring: "v1..2.stl" is a fine filename.
    # A blank storage_path is refused rather than resolving to the prefix.
    def key_for(node)
      rel = node.storage_path.to_s
      raise NotFound, "node #{node.node_id.inspect} has no storage_path" if rel.blank?
      key_for_rel(rel)
    end

    # The guard itself, on a relative path, for the write path that has no node yet. One copy: two
    # copies of a security check drift.
    def key_for_rel(rel)
      rel = rel.to_s
      if rel.start_with?("/") || rel.split("/").include?("..")
        raise NotFound, "storage_path escapes the library prefix: #{rel.inspect}"
      end
      [ @prefix, rel ].compact.join("/")
    end

    # Mirrors Share#leaf!: `.` and `..` pass File.basename, so they are named explicitly, which keeps
    # every `name` away from the escape guard.
    def leaf!(name)
      return unless name.blank? || File.basename(name.to_s) != name.to_s || %w[. ..].include?(name.to_s)
      raise NotFound, "#{name.inspect} is not a leaf name (the directory is parent_node_id's job)"
    end

    # The write path must never create a key the observer skips (§14b): an object under `.trash`
    # is a live node no scan can pair, and the mass-deletion guard then refuses every later scan.
    # `leaf!` cannot catch it. Every writing verb asks, move's destination included.
    #
    # TRASH_PREFIX, never a second ".trash" literal: the skip and this guard are one fact.
    # Root-anchored, since a nested `cad/.trash` is the user's own folder.
    def observable!(rel)
      # OS clutter uses the same Library::OsClutter predicate the observer skips on. TEMP_PREFIX is
      # absent on purpose: it is a Share concept (no temp keys here), so such an object is
      # observable. Everything under `.git` is unobservable, and the marker itself is refused too
      # (git creates the real one; a hand-made one switches off intake filing for the folder), as on
      # Share. `marker_prefix` is non-nil at or beneath the marker, so one term covers both.
      return unless rel.to_s.split("/").first == Library::Scanner::TRASH_PREFIX ||
                    Library::OsClutter.ignore?(rel) ||
                    Library::RepoMetadata.marker_prefix(rel).present?
      raise NotFound, "#{rel.inspect} is a reserved path the library scan does not index"
    end

    def join_rel(dir_rel, name) = dir_rel.blank? ? name.to_s : "#{dir_rel}/#{name}"

    # A restored row's path: the root's `rel` plus its path beneath (nil for the root itself, which
    # join_rel would turn into a trailing slash, a different key).
    def beneath_rel(rel, beneath) = beneath ? "#{rel}/#{beneath}" : rel

    # Blank means the root (join_rel turns a nil dir into a bare name).
    #
    # `live: false` admits tombstoned directories, for `undelete` alone, and S3 needs it more than
    # Share: dir nodes are synthesized from key prefixes, so trashing the last file in a folder makes
    # the next scan tombstone the folder. Refusing would make the last file in any folder
    # unrestorable. Writing the key back makes the prefix exist again and the scan revives the same
    # dir node. Writes keep `live: true` on purpose, as on Share.
    def parent_dir_rel!(user, parent_node_id, live: true)
      return nil if parent_node_id.blank?
      scope = live ? user.nodes.present : user.nodes
      parent = scope.find_by(node_id: parent_node_id, kind: "dir") ||
               raise(NotFound, "parent #{parent_node_id.inspect} is not a " \
                               "#{'live ' if live}directory")
      # Blank means the root, so a pathless parent would silently relocate the file to the top of
      # the library.
      raise NotFound, "parent #{parent_node_id.inspect} has no storage_path" if parent.storage_path.blank?
      parent.storage_path
    end

    # Reads the cap plus one byte, as #read does, so an oversize upload is refused rather than
    # silently truncated.
    def read_capped!(io)
      bytes = io.read(MAX_BYTES + 1).to_s.b
      raise NotFound, "file exceeds #{MAX_BYTES} bytes" if bytes.bytesize > MAX_BYTES
      bytes
    end

    # Time to unix nanoseconds, the column's unit. Must match the observer's formula exactly, or
    # every written file looks changed on the next scan.
    def nanos(time) = time.to_i * 1_000_000_000 + time.nsec

    # The store's own clock for a file row #write is creating, or FetchError before any row is
    # written; the next scan indexes the object. Never Time.now (the next scan would see a change).
    # The other verbs differ on purpose: #mkdir writes nil (S3 dirs have no date), #move and
    # #restored_stat keep the mtime they have.
    def head_mtime!(rel, head)
      return nanos(head.last_modified) if head.last_modified

      raise FetchError, "#{rel.inspect}: the store's HEAD carried no usable Last-Modified; " \
                        "the object is left for the next scan"
    end

    # Is there a library at this prefix at all? Share#library_present?'s twin: a wrong prefix or a
    # revoked credential lists empty, as an unmounted share is an empty directory. One key answers it.
    def library_present?
      @client.list_objects_v2(bucket: @bucket, prefix: listing_prefix, max_keys: 1).contents.any?
    rescue ::Aws::S3::Errors::ServiceError, ::Seahorse::Client::NetworkingError
      # Can't list: not a healthy library, so the caller answers retryable. Answering true here would
      # turn an outage into "your file is gone".
      false
    end

    # A tombstoned node is gone on every backend. Duplicated from Share, not shared through a base
    # class, so neither backend's assumptions leak into the other.
    def live_node!(user, node_id)
      user.nodes.present.find_by(node_id:) ||
        raise(NotFound, "node #{node_id.inspect} is deleted or does not exist")
    end

    # The one place a node becomes a FileInfo, shared by stat and stat_all so the browse and detail
    # views cannot disagree. Share has its own copy; the read contract keeps them equal.
    def file_info(node)
      FileInfo.new(
        node_id: node.node_id,
        name: node.name,
        kind: node.kind,
        size: node.size.to_i,
        mtime: node.mtime,
        content_token: node.content_hash
      )
    end

    def build_client(region:, access_key_id:, secret_access_key:, endpoint:)
      # Required lazily: the gem is `require: false`, so other backends and tests that inject
      # `client:` never load it.
      require "aws-sdk-s3"
      opts = { region:, access_key_id:, secret_access_key:, force_path_style: true }
      # Path-style: SeaweedFS and MinIO need it, R2 accepts it, and #presigned_origin relies on it.
      opts[:endpoint] = endpoint if endpoint.present?
      Aws::S3::Client.new(**opts)
    end
  end
end
