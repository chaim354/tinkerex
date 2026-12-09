# frozen_string_literal: true

module FileLayer
  class ChunkRemote
    # Pulls changelog deltas from the sync server and applies them to this app's own `nodes`, so
    # chunk_remote reads are local SQL and the WAN is never in the metadata path (CLAUDE.md §2).
    # Wire shapes: docs/sync-protocol.md in tinkerex-sync.
    #
    # One upsert for every op, not a branch per op: each entry carries the node's full post-change
    # state, so applying it is "make the local row equal that". A per-op state machine would be six
    # chances to disagree with the server about a state it already told us.
    class ChangelogSync
      PAGE = 500

      Result = Data.define(:applied, :cursor, :resynced) do
        def to_s = "applied=#{applied} cursor=#{cursor} resynced=#{resynced}"
      end

      def initialize(user, transport:)
        # Parents of live files applied by THIS pull, for the project-intake nudge (see #call).
        @nudge_parents = Set.new
        @user = user
        @transport = transport
      end

      # Pulls until caught up. Returns a Result; raises FileLayer::FetchError on a wire failure,
      # which the caller renders as a retryable 503 rather than as an empty library.
      #
      # The first page also answers the gap question (`oldest_seq`/`head_seq` ride on every
      # response). Do not add a separate probe: two observations of the server for one decision let a
      # prune land between them and a page with a hole be applied.
      def call
        resynced = false
        applied = 0
        body = fetch_changes

        # The gap is decided once, outside the loop, on purpose. An emptied changelog reports
        # `oldest_seq` = `head_seq + 1`, above the cursor a resync leaves, so asking per page would
        # resync forever.
        if gapped?(body)
          # False when another pull overtook the tree this one read: nothing was re-read.
          resynced = full_resync(head_seq: body["head_seq"].to_i)
          # The pre-resync page is discarded, never applied: it was computed against a worthless
          # cursor, and applying it would write pre-prune state over the resynced tree and feed
          # stale arrivals to the intake nudge (docs/invariants/project-intake.md).
          body = fetch_changes
        end

        loop do
          before = cursor
          entries = body["changes"] || []
          break if entries.empty?

          applied += apply_page(entries)

          # The cursor must strictly advance. Without this, a server replaying a page (or an edit
          # that drops the cursor write) loops forever on full pages, holding a request or job with
          # no error. `<=`, not `==`: a cursor that went backwards loops just as happily.
          raise FileLayer::FetchError,
                "sync server changelog did not advance past seq #{before} -- refusing to loop" if cursor <= before

          # Page at a time, committing the cursor as we go: one transaction around a large first
          # sync would be one long lock, and an interruption would discard all of it. A crash
          # resumes from the last committed page.
          break if entries.size < PAGE

          body = fetch_changes
        end

        # This pull is where the app learns a device pushed a file, so it nudges project-folder
        # filing (§12.10) instead of leaving the file for the periodic sweep.
        #
        # After the loop, not inside it: one `exists?` for the whole catch-up, none for a pull that
        # applied nothing. `full_resync` deliberately does not feed it: re-applying the whole tree
        # would make every file look like an arrival, and the periodic sweep covers that case.
        nudge_project_intake

        Result.new(applied:, cursor:, resynced:)
      end

      private

      # Best-effort: `nudge_parents` swallows and logs. The cursor is already committed, so a
      # failure here must never look like a failed pull.
      def nudge_project_intake
        return if @nudge_parents.empty?

        ProjectIntakeJob.nudge_parents(user: @user, parent_node_ids: @nudge_parents.to_a)
      end

      def cursor = @user.remote_sync_cursor

      # The cursor is a high-water mark, only ever raised. Every transaction that applies anything
      # starts here: read the committed value under the user's row lock and bring this pull's User
      # up to it.
      #
      # Nothing serializes a request's pull against the recurring job or another request, and each
      # entry carries the node's state as of the fetch. Without this, a pull that fetched earlier
      # and applied later would write older rows over newer ones and move the cursor backwards. With
      # it, such a pull skips every entry at or below the committed cursor, which is sound because
      # any later change to a node has a later entry.
      #
      # The lock is taken first, before any row is written (§14e), and never held across the network.
      # On SQLite it is a no-op (IMMEDIATE transactions already serialize). Ruby's `max`, never a
      # database GREATEST (§14e).
      def adopt_committed_cursor
        committed = @user.class.lock.where(id: @user.id).pick(:remote_sync_cursor).to_i
        @user.remote_sync_cursor = committed
        @user.clear_attribute_changes(%w[remote_sync_cursor])
        committed
      end

      # `limit: PAGE` is the server's own default (it clamps to 1..2000).
      def fetch_changes = @transport.get("/v1/changes", { since: cursor, limit: PAGE })

      # Retention can prune the changelog; a cursor below what survives means the delta has a hole,
      # and applying it leaves a silently wrong tree. The answer is to stop trusting the cursor and
      # re-read the whole tree.
      #
      # A first sync (cursor 0) is not a gap, just the beginning; calling it one would make every
      # first sync a "resync" and the signal useless.
      #
      # Do not tidy `cursor < oldest` here: the Rust client spells it `oldest_seq > cursor + 1`, and
      # that divergence is a wire-spec question for tinkerex-sync (§14j). Changing it on one side
      # makes the two clients disagree about the same server.
      def gapped?(body)
        oldest = body["oldest_seq"].to_i
        cursor.positive? && oldest.positive? && cursor < oldest
      end

      # Re-reads /v1/tree, which returns only live nodes, then marks anything local the server did
      # not mention as deleted. Without that sweep a resync is additive and every file deleted while
      # we were behind stays visible forever.
      #
      # -> true once applied; false when the mirror has overtaken it. The tree is read at `head_seq`;
      # if another pull has since moved the mirror past that, this tree is older than the mirror and
      # applying it would overwrite newer rows and tombstone new nodes, with no later pull to repair
      # them. So every transaction asks first, and an overtaken resync stops where it is.
      def full_resync(head_seq:)
        seen = []
        after_id = 0

        loop do
          body = @transport.get("/v1/tree", { after_id:, limit: 1000 })
          nodes = body["nodes"] || []
          break if nodes.empty?

          overtaken = @user.transaction do
            next true if adopt_committed_cursor > head_seq

            nodes.each do |n|
              # A tree node carries its content flat (`version_id`, `size`, `manifest` beside its
              # name), where a change entry nests `version`; this arm reads its own shape so a
              # resync repairs content as well as place. No `version_id` means no content in this
              # reply (a directory, a symlink, an unresolvable version): pass nil, never the empty
              # slice, which is truthy and would wipe the row's version and size.
              version = n["version_id"] ? n.slice("version_id", "size") : nil
              upsert(n, deleted: false, version:, manifest: n["manifest"])
            end
            false
          end
          return false if overtaken

          seen.concat(nodes.map { |n| n["node_id"] })
          after_id = body["next_after_id"].to_i
          break if after_id.zero?
        end

        @user.transaction do
          next false if adopt_committed_cursor > head_seq

          @user.nodes.present.where.not(node_id: seen).update_all(deleted: true) if seen.any?
          @user.update_column(:remote_sync_cursor, head_seq)
          true
        end
      end

      # -> how many entries were applied: those above the committed cursor. The rest are already in
      # the mirror, so they are neither written, counted nor nudged for.
      def apply_page(entries)
        applied = 0
        @user.transaction do
          committed = adopt_committed_cursor
          entries.each do |entry|
            next if entry["seq"].to_i <= committed

            applied += 1
            node = entry["node"]
            if node
              # A change entry carries content at the entry level, beside `node`, and only on a
              # `put` whose version still resolves. Otherwise both are absent and `upsert` leaves the
              # row's content alone rather than nulling it.
              upsert(node, deleted: node["deleted"], version: entry["version"], manifest: entry["manifest"])
              # Only a live file can need filing, so only its parent is collected. Whether that is a
              # project folder is asked once per pull in `nudge_project_intake`, never per entry.
              if !node["deleted"] && node["kind"] == "file" && node["parent_node_id"].present?
                @nudge_parents << node["parent_node_id"]
              end
            else
              # No node payload: the node was hard-removed since the entry was written. Mark the
              # local row deleted; creating one from node_id alone would invent a nameless row.
              @user.nodes.where(node_id: entry["node_id"]).update_all(deleted: true)
            end
          end
          @user.update_column(:remote_sync_cursor, [ committed, entries.last["seq"].to_i ].max)
        end
        applied
      end

      # Content arrives as explicit arguments, never dug out of `payload`, because the two wire
      # shapes keep it in different places; each caller reads its own. Required keywords, not
      # defaults, so a caller that forgets them is an ArgumentError rather than silently stale
      # content. `version` nil means "no content in this payload" and leaves the row's own alone.
      #
      # `size` is copied from the version onto the node at apply time, which is what lets `stat_all`
      # be one query.
      def upsert(payload, deleted:, version:, manifest:)
        row = @user.nodes.find_or_initialize_by(node_id: payload["node_id"])
        row.parent_node_id = payload["parent_node_id"]
        row.name = payload["name"]
        row.kind = payload["kind"]
        row.mode = payload["mode"]
        row.mtime = payload["mtime"]
        row.deleted = !!deleted

        if version
          row.current_version_id = version["version_id"]
          row.size = version["size"]
          # The manifest must be kept: /v1/chunks/download only presigns hashes it is given, so
          # without it byte reads could not name the chunks they need.
          store_manifest(version["version_id"], manifest)
        end
        row.symlink_target = Base64.decode64(payload["symlink_target"]) if payload["symlink_target"]

        row.save!
      end

      # Idempotent by delete-then-insert: a resync re-applies versions this app already has, and
      # `insert_all` would collide on the unique (user, version, seq) index. Replacing rather than
      # skipping keeps the server as the source of truth for what a version is made of.
      def store_manifest(version_id, manifest)
        return if version_id.blank? || manifest.blank?

        RemoteManifestChunk.where(user_id: @user.id, version_id:).delete_all
        rows = manifest.each_with_index.map do |c, i|
          { user_id: @user.id, version_id:, seq: i, chunk_hash: c["hash"],
            offset: c["offset"], length: c["length"], created_at: Time.current, updated_at: Time.current }
        end
        RemoteManifestChunk.insert_all(rows)
      end
    end
  end
end
