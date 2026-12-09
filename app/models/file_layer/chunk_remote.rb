# frozen_string_literal: true

module FileLayer
  # The maker app as a sync client (LIBRARY_BACKEND=chunk_remote; CLAUDE.md §6, §14a). Reads are
  # local SQL against the `nodes` mirror ChangelogSync keeps; writes go over the wire to a
  # standalone sync server. The sync engine is never loaded in this process.
  class ChunkRemote
    # `port_writable` false: uploads use the presigned two-phase flow, not "cannot accept uploads"
    # (§14a).
    #
    # `presignable` false: `presignable?` means "download returns a Redirect", and this adapter
    # cannot redirect. The URL would be signed by another server whose store this app cannot see (a
    # local-backed sync server would send the browser into someone else's app), it carries no
    # disposition or filename, and redirecting a multi-chunk file is silent truncation. That the
    # server presigns for our own inbound fetch is a different question.
    #
    # `local_worktree` false: the bytes are remote, and the maker's own machine has the repository
    # checked out with real git, so a server-side commit would move refs under a live working copy.
    CAPABILITIES = Capabilities.new(
      versioned: true, syncable: true, presignable: false,
      scannable: false, port_writable: false, local_worktree: false
    ).freeze

    # `write` exists in order to refuse: it takes an IO, and a server-side byte write would push
    # bytes through Rails (§15). Uploads use the two-phase presigned pair. NotImplementedError must
    # stay unrescued: the caller used the wrong door, so a 501 would be wrong (§14a).
    WRITE_MSG = "chunk_remote uploads go through begin_upload/finalize_upload, not write"

    # The full port signature is accepted so a wrong-door call gets WRITE_MSG, not an ArgumentError.
    # `expect_token:` is ignored: this backend's staleness answer is the upload's `base_version_id`,
    # which the sync server turns into a recorded conflict rather than an overwrite.
    def write(_user, parent_node_id: nil, name: nil, io: nil, replace: false, expect_token: nil)
      raise NotImplementedError, WRITE_MSG
    end

    # Test seams. `transport:` and `chunk_fetch:` are separate because they talk to different
    # servers (the sync server with a device token; object storage with no credential of ours).
    # An injected `transport:` is used for every user on purpose, so a test can exercise the verbs
    # without per-user token resolution; a real transport is per user (#transport). `provisioning:`
    # fakes lazy provisioning of a user with no token yet.
    def initialize(transport: nil, chunk_fetch: ChunkFetch, provisioning: nil)
      @transport = transport
      @chunk_fetch = chunk_fetch
      @provisioning = provisioning
    end

    def capabilities = CAPABILITIES

    # Downloads stream, so there is no store origin for the CSP's `connect-src` to name. Answered
    # nil rather than undefined, because the policy asks the port on every response.
    def presigned_origin = nil

    # ── Metadata reads: local SQL, no wire ──
    #
    # These answer from the mirror, so a sync server that is down makes the library stale, never
    # hung or failing (CLAUDE.md §2). Never add a changelog pull to a read path to close that
    # staleness: freshness is the recurring job's (§14a).

    def stat(user, node_id:)
      file_info(live_node!(user, node_id))
    end

    # One query: ChangelogSync records size on the node, so there is nothing to join. The contract
    # asks only that the count be constant in N. A missing node is an absent key, not a raise, so a
    # row tombstoned mid-page cannot 404 the page (§14a).
    def stat_all(user, node_ids:)
      user.nodes.present.where(node_id: node_ids).to_h { |n| [ n.node_id, file_info(n) ] }
    end

    # The sync server's trash is exactly its deleted nodes, which the mirror already holds.
    def trashed(user)
      user.nodes.where(deleted: true).order(updated_at: :desc, name: :asc).map do |n|
        TrashEntry.new(node_id: n.node_id, name: n.name, kind: n.kind,
                       size: n.size, deleted_at: n.updated_at)
      end
    end

    # ── Byte reads: the manifest is local, the bytes are not ──
    #
    # POST /v1/chunks/download presigns the hashes and the bytes come straight from object storage;
    # the sync server never proxies a byte.

    def read(user, node_id:, content_token: nil)
      node = live_node!(user, node_id)
      version_id = content_token.presence || node.current_version_id
      manifest = manifest_for(user, version_id)
      raise NotFound, "no manifest for #{node_id.inspect} at #{version_id.inspect}" if manifest.empty?

      # The port's cap (MAX_BYTES), checked from the manifest before anything is presigned.
      # Summed over entries, never unique hashes: chunking dedupes, and uniquing would under-count a
      # file with repeated blocks. Not `node.size` either: `content_token` may name an older version.
      # NotFound for "too big" is a known wart shared with Share and S3: the port has no name for
      # terminal-but-present.
      raise NotFound, "file exceeds #{MAX_BYTES} bytes" if manifest.sum(&:length) > MAX_BYTES

      urls = presign(user, manifest.map(&:chunk_hash))
      +"".b.tap { |buf| manifest.each { |c| buf << fetch_chunk(c, urls) } }
    end

    # Always streams, never redirects (see CAPABILITIES for why a redirect is unsafe here). The cost
    # is that download bytes pass through this app, a departure from §15 like share's, for the same
    # reason: there is nothing we can safely presign. The inbound fetch is still direct from storage.
    def download(user, node_id:, disposition:, content_type: nil)
      node = live_node!(user, node_id)
      manifest = manifest_for(user, node.current_version_id)
      raise NotFound, "no manifest for node #{node_id.inspect}" if manifest.empty?

      # The presign stays eager so a sync server that is down surfaces as FetchError (a 503 with
      # headers still unsent), not mid-body. A ranged request fetches only the chunks it covers.
      urls = presign(user, manifest.map(&:chunk_hash))
      Delivery::Stream.new(
        enum: Enumerator.new { |y| manifest.each { |c| y << fetch_chunk(c, urls) } },
        # Summed over entries, as in #read: the stream emits every entry, repeats included.
        size: manifest.sum(&:length),
        slice: ->(range) { byte_range(manifest, urls, range) }
      )
    end

    # ── Metadata mutations: decided locally, performed remotely ──
    #
    # Collision checks run against the mirror, because the server's endpoints take whatever name
    # they are given. It is a check, not a lock: another device can take the name between our check
    # and the server's write, and only a new server endpoint could close that.
    #
    # Every mutation pulls afterwards rather than inventing the row it thinks it made (the endpoints
    # answer `{seq:}`, not a node). `#move` inside `#batch` is the one deliberate exception.

    # Library::Broadcast's chunk_remote arm: coalesces the changelog pull that each `#move` would
    # otherwise pay into one pull when the batch closes (§14a).
    #
    # State lives in a `Thread.current` frame, never an ivar on `self`: FileLayer.current is one
    # instance shared by every Puma thread, so state on the object would leak one request's batch
    # into another's mutation. A batch re-entered by the same user joins the open one (intake nests
    # them); a different user's pushes its own frame.
    #
    # The pull runs in `ensure`, on any exit: every move before an exception has already committed
    # on the server, so skipping the pull would leave the mirror stale exactly when something went
    # wrong.
    BATCH_KEY = :chunk_remote_refresh_batch

    def batch(user)
      outer = Thread.current[BATCH_KEY]
      return yield if outer && outer[:user_id] == user.id

      Thread.current[BATCH_KEY] = { user_id: user.id, dirty: false }
      begin
        yield
      ensure
        active = Thread.current[BATCH_KEY]
        Thread.current[BATCH_KEY] = outer
        refresh!(user) if active && active[:dirty]
      end
    end

    def mkdir(user, parent_node_id: nil, name: nil)
      existing = user.nodes.present.find_by(parent_node_id:, name:, kind: "dir")
      return file_info(existing) if existing

      destination_vacant!(user, parent_node_id, name)
      node_id = SecureRandom.uuid
      transport(user).post("/v1/nodes", { node_id:, parent_node_id:, name:, mode: 0o755,
                                          mtime: (Time.current.to_f * 1e9).to_i })
      refresh!(user)
      stat(user, node_id:)
    end

    # The only verb that may defer its pull (`#refresh_or_defer!`). Do not make mkdir, delete,
    # undelete or finalize_upload "uniform" with it: each needs the mirror current before it returns
    # (mkdir, undelete and finalize_upload hand back state read from the row the pull just wrote),
    # and Library::Folder#ensure_segment reads a new folder's row right after
    # mkdir, so deferring there raises RecordNotFound. No caller trusts `move`'s return value
    # (Node::Move reloads the row), which is what makes deferring safe here and only here.
    def move(user, node_id: nil, new_parent_node_id: nil, new_name: nil)
      live_node!(user, node_id)
      destination_vacant!(user, new_parent_node_id, new_name, except_node_id: node_id)
      transport(user).post("/v1/nodes/#{node_id}/move",
                           { new_parent_node_id:, new_name: })
      refresh_or_defer!(user)
      stat(user, node_id:)
    end

    # Returns nil. A directory delete must reach the server's cascading delete in one call, never a
    # per-node substitute (§14a).
    def delete(user, node_id: nil)
      live_node!(user, node_id)
      transport(user).delete("/v1/nodes/#{node_id}")
      refresh!(user)
      nil
    end

    # NotFound for a node that never existed. Checks `exists?`, not `present`: the node being
    # deleted is the whole precondition. An orphaned restore comes back from the server as a 409,
    # refused rather than reparented to the root (§14a).
    def undelete(user, node_id: nil)
      user.nodes.exists?(node_id:) || raise(NotFound, "node #{node_id.inspect} does not exist")
      transport(user).post("/v1/trash/#{node_id}/restore", {})
      refresh!(user)
      stat(user, node_id:)
    end

    # ── The two-phase upload ──
    #
    # `begin_upload` asks the sync server to presign PUT URLs for the chunks it is missing; the
    # caller puts the bytes straight at storage and then finalizes, so neither server holds a byte
    # (§15).
    #
    # No `device:`: the server attributes the commit to the device its bearer token names, and no
    # upload may mint a `devices` row (§14a).
    def begin_upload(user, name:, size:, manifest:, parent_node_id: nil,
                     node_id: nil, base_version_id: nil, mtime: nil, mode: nil)
      node_id ||= SecureRandom.uuid
      body = transport(user).post("/v1/commit", {
        commit_id: SecureRandom.uuid, node_id:, parent_node_id:, name:, base_version_id:,
        size:, mtime: mtime || (Time.current.to_f * 1e9).to_i, mode:, manifest:
      })

      UploadBegun.new(commit_id: body["commit_id"], node_id:,
                      put_urls: body["put_urls"] || {}, missing: Array(body["missing"]))
    end

    # Writes one chunk's bytes for a server-side caller (Addons::LibraryOutput), which has no
    # browser to hand presigned URLs to. A port verb rather than a shared helper because only the
    # adapter knows where the bytes may go; here the presigned URL points at the sync server's
    # object storage, never back at this app, so an outbound PUT is safe and relays nothing (§14a).
    #
    # `begun:` is the UploadBegun `#begin_upload` returned. `.fetch(hash)` is unrescued on purpose:
    # `put_urls` covers exactly `missing`, so a miss is a caller bug, not a wire condition.
    def put_chunk(_user, begun:, hash:, bytes:)
      @chunk_fetch.put(begun.put_urls.fetch(hash), bytes)
    end

    # No `broadcast:`: the server nudges the user's devices on every finalize; this app is one of
    # its clients, not the notifier (§14a).
    def finalize_upload(user, commit_id:, verify: true)
      body = transport(user).post("/v1/commit/#{commit_id}/finalize", { verify: })
      version_id = body["version_id"]
      refresh!(user)

      # Finds the node by the version the server just made, from the freshly pulled mirror, rather
      # than keeping local state about which node a commit belonged to.
      node = user.nodes.present.find_by(current_version_id: version_id)
      UploadFinalized.new(version_id:, seq: body["seq"], info: node ? file_info(node) : nil)
    end

    private

    def manifest_for(user, version_id)
      return [] if version_id.blank?

      RemoteManifestChunk.where(user_id: user.id).for_version(version_id).to_a
    end

    # One round trip for the whole file, not one per chunk.
    def presign(user, hashes)
      body = transport(user).post("/v1/chunks/download", { hashes: hashes.uniq })
      body["urls"] || {}
    end

    # A hash the server declined to presign (gone, or never ours) is NotFound, never a nil that
    # concatenates into a silently short file.
    def fetch_chunk(chunk, urls)
      url = urls[chunk.chunk_hash]
      raise NotFound, "sync server did not presign chunk #{chunk.chunk_hash}" if url.blank?

      bytes = @chunk_fetch.get(url)
      raise NotFound, "chunk #{chunk.chunk_hash} could not be fetched" if bytes.nil?

      bytes
    end

    # Bytes `first..last` of the stream #download emits, fetching only the chunks they fall in.
    # Positions come from the manifest's lengths summed in seq order, never from the mirrored
    # `offset` column, so a range and the whole file cannot disagree about where a byte is.
    #
    # A chunk whose bytes are not its recorded length raises rather than being sliced: every later
    # position would be wrong, and a Content-Length has already been promised. Lazy, so fetches
    # happen as the body is written.
    def byte_range(manifest, urls, range)
      position = 0
      covering = manifest.filter_map do |chunk|
        start = position
        position += chunk.length
        [ chunk, start ] if start <= range.end && position > range.begin
      end

      Enumerator.new do |y|
        covering.each do |chunk, start|
          bytes = fetch_chunk(chunk, urls)
          unless bytes.bytesize == chunk.length
            raise NotFound, "chunk #{chunk.chunk_hash} is #{bytes.bytesize} bytes; the manifest says #{chunk.length}"
          end

          from = [ range.begin - start, 0 ].max
          to = [ range.end - start, chunk.length - 1 ].min
          y << bytes.byteslice(from, to - from + 1)
        end
      end
    end

    # `#move`'s deferral, kept out of `#refresh!` so `#refresh!` stays unconditional for every other
    # caller. Marks the open batch dirty when one is open for this user; otherwise pulls now.
    def refresh_or_defer!(user)
      batch = Thread.current[BATCH_KEY]
      if batch && batch[:user_id] == user.id
        batch[:dirty] = true
      else
        refresh!(user)
      end
    end

    # Pulls the changelog after a write, so the mirror (and the FileInfo `stat` returns from it)
    # reflects what the server did rather than what we asked for.
    def refresh!(user)
      ChangelogSync.new(user, transport: transport(user)).call
    end

    # `except_node_id` makes a move onto a node's own current name a no-op, not a self-collision.
    def destination_vacant!(user, parent_node_id, name, except_node_id: nil)
      taken = user.nodes.present.where(parent_node_id:, name:)
      taken = taken.where.not(node_id: except_node_id) if except_node_id
      return unless taken.exists?

      raise UnsupportedOperation, "#{name.inspect} already exists in that folder"
    end

    def live_node!(user, node_id)
      user.nodes.present.find_by(node_id:) ||
        raise(NotFound, "node #{node_id.inspect} is deleted or does not exist")
    end

    # `content_token` is the version id: it is what a caller hands back to `read` and what previews
    # store to decide staleness, so changing its spelling would invalidate every stored preview.
    def file_info(node)
      FileInfo.new(
        node_id: node.node_id, name: node.name, kind: node.kind,
        size: node.size.to_i, mtime: node.mtime, content_token: node.current_version_id
      )
    end

    # Per user and never cached (§14a). FileLayer.current is one instance for the whole process, so
    # an ivar memo here would be process-wide: the first caller's token would serve every user, and
    # two maker users would see each other's libraries. `Thread.current` is no better: Puma reuses
    # threads across requests, so a later user would get an earlier user's (or a since-rotated)
    # token. There is nothing worth caching anyway: `Transport.new` opens no connection. Any cache
    # keyed on less than the user is the shape of the bug.
    #
    # The one exception is a constructor-injected `@transport`, returned for every user on purpose
    # (a test seam, not a cache).
    def transport(user)
      return @transport if @transport

      Transport.new(base_url: ENV.fetch("CHUNK_REMOTE_URL"), token: device_token_for(user))
    end

    # This user's own device token, provisioning a remote library on first use (Provisioning).
    def device_token_for(user)
      user.sync_device_token.presence || provisioning.call(user)
    end

    # Memoized on `self`, which is safe here, unlike the transport: Provisioning holds no per-user
    # state. Its admin transport carries SYNC_ADMIN_TOKEN, one operator credential for every user.
    def provisioning
      @provisioning ||= Provisioning.new
    end
  end
end
