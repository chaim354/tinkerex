module FileLayer
  # A plain mounted directory (SMB/NFS) the user owns and manages. The file on disk is the truth,
  # so `content_token` is its content hash: it identifies the bytes but does not imply they are
  # recoverable. Share is current-state only; restoring old versions is chunk_remote's (§14a).
  #
  # `nodes` is still the catalog (the scanner indexes into it), so the maker layer works unchanged.
  class Share
    # A `root:` given here is fixed (tests build adapters over their own tmpdirs).
    def initialize(root: nil)
      @root = Pathname.new(root).expand_path if root
    end

    # Otherwise the root is the mount plus the folder chosen in settings, asked per call and never
    # captured at construction (§14a): FileLayer.current is one adapter per process and the job
    # supervisor forks its workers, so a captured root would keep serving the old folder in every
    # worker. The setting is cached per request and per job, so one request sees one root.
    def root = @root || Tinkerex::LibraryRoot.path

    def capabilities
      # No history, no sync, nothing to presign (a mounted directory has no URL signer). Scannable,
      # because the user also writes here in Finder. Port-writable: the UI posts bytes to #write.
      # The only local worktree: a repository inside the library can be opened by git in place,
      # which is why committing is share-only. See Capabilities for what each one asks.
      Capabilities.new(versioned: false, syncable: false, presignable: false, scannable: true,
                       port_writable: true, local_worktree: true)
    end

    # Nothing to presign, so nothing for the CSP's `connect-src` to name. Answered nil rather than
    # undefined because the policy asks the port on every response.
    def presigned_origin = nil

    def stat(user, node_id:)
      file_info(live_node!(user, node_id))
    end

    # One query for the whole list; a missing node is an absent key, not a raise (§14a). The share
    # itself is not touched: a browse view must not put a NAS round trip behind every row.
    def stat_all(user, node_ids:)
      user.nodes.present.where(node_id: node_ids).to_h { |n| [ n.node_id, file_info(n) ] }
    end

    # What is in the trash: the files we moved to `.trash/<root id>/<root name>/...`.
    #
    # `storage_path: nil` is the filter because it is the two-tombstone-kinds distinction (§14a):
    #
    #   - a trash tombstone (`delete`): bytes in `.trash`, storage_path NULLed so no scan can revive
    #     it by path, `trash_root_node_id` naming its entry. `undelete` moves it back.
    #   - a scan tombstone (Reconciler): the user removed the file in Finder, the bytes are gone, and
    #     the row keeps its storage_path so a returning file revives its node. Nothing to restore,
    #     so listing it would offer a Restore button that cannot work.
    #
    # A trash tombstone whose bytes the purge job has reclaimed is still listed (the purge never
    # touches rows), and its Restore raises NotFound. Checking would cost a NAS stat per row per
    # page load; the filter does not claim the bytes are still there.
    def trashed(user)
      user.nodes.where(deleted: true, storage_path: nil).order(updated_at: :desc, name: :asc)
          .map do |n|
        TrashEntry.new(node_id: n.node_id, name: n.name, kind: n.kind,
                       size: n.size, deleted_at: n.updated_at)
      end
    end

    def read(user, node_id:, content_token: nil)
      node = live_node!(user, node_id)

      # Share keeps no history, so a token that isn't the current content is gone. Raise rather
      # than serve current bytes: previews key on this token.
      if content_token.present? && content_token != node.content_hash
        raise NotFound, "content #{content_token.inspect} is not current (share keeps no history)"
      end

      path = absolute_path(node)
      size = File.size(path)
      raise NotFound, "file exceeds #{MAX_BYTES} bytes" if size > MAX_BYTES
      File.binread(path)
    rescue Errno::ENOENT => e
      # An unmounted share makes every file vanish with ENOENT at once, indistinguishable from one
      # deleted file. NotFound is terminal, so when the whole library seems gone, answer retryable:
      # an emptied library retried is harmless, a live library burned to "failed" is not (§14a).
      unless library_present?
        raise FetchError, "#{node_id.inspect}: ENOENT and the library root looks unmounted"
      end
      # The library is there and this one file isn't. Genuinely gone: terminal.
      raise NotFound, "#{node_id.inspect}: #{e.class}"
    rescue SystemCallError => e
      # Every other errno is transient (stale NFS handle, EHOSTDOWN, EIO...), and an SMB/NFS mount
      # can produce more than we could list, so the default must be retryable. A raw Errno would
      # burn a preview to a permanent "failed"; FetchError is retried. Only ENOENT is terminal.
      raise FetchError, "#{node_id.inspect}: #{e.class} (#{e.message})"
    end

    # Hands the browser the file as a path: a mounted directory has nothing to presign, so §15
    # cannot hold here (§14a's deliberate departure; do not "fix" it back). The path keeps a 2 GB
    # file off the Rails heap.
    #
    # Resolved through #absolute_path, the same choke point #read uses: SendFile itself guarantees
    # nothing, and this is all that stands between a poisoned storage_path and send_file.
    #
    # `disposition:` is required even though this adapter never reads it (send_file applies it in
    # the controller), so a caller cannot learn to omit it here and then break S3, which signs it
    # into the URL.
    #
    # The existence check must stay here, not in the controller. Without it a vanished file reaches
    # send_file and 500s; and only this class can tell a deleted file (NotFound) from an unmounted
    # share (FetchError), as #read does. The file can still vanish between this stat and
    # send_file's open: a narrow, accepted race.
    def download(user, node_id:, disposition:, content_type: nil)
      path = absolute_path(live_node!(user, node_id))
      File.stat(path) # raises; the rescues below map it exactly as #read does
      Delivery::SendFile.new(path: path.to_s)
    rescue Errno::ENOENT => e
      unless library_present?
        raise FetchError, "#{node_id.inspect}: ENOENT and the library root looks unmounted"
      end
      raise NotFound, "#{node_id.inspect}: #{e.class}"
    rescue SystemCallError => e
      # Every other errno is transient, as in #read.
      raise FetchError, "#{node_id.inspect}: #{e.class} (#{e.message})"
    end

    # Stores new bytes at `name` under `parent_node_id` and indexes them, so the node exists the
    # instant the caller can attach to it.
    #
    # No transaction: a filesystem write cannot be rolled back. If `create!` fails after the rename,
    # the bytes are on disk with no row, and the next scan indexes them.
    #
    # `replace: true` opts in to overwriting the file at this path; the clobber refusal stays the
    # default (§14a). It must reuse the existing node, never delete-then-create, which would silently
    # orphan every attachment, BOM link and tag. On a vacant path it is an ordinary create.
    #
    # `expect_token:` is checked against the disk, not the catalog: the catalog lags the disk until
    # the next scan, so comparing against `stat` would let a Finder edit made in between be silently
    # overwritten. It is the same streaming sha256 the scan computes, hashed every time with no mtime
    # shortcut, so there is one definition of "changed". nil means no check.
    def write(user, parent_node_id: nil, name: nil, io: nil, replace: false, expect_token: nil)
      leaf!(name)
      rel = join_rel(parent_dir_rel!(user, parent_node_id), name)
      observable!(rel)
      dest = resolve_inside!(rel)
      existing = (user.nodes.present.find_by(storage_path: rel, kind: "file") if replace)
      raise UnsupportedOperation, "#{rel.inspect} already exists" if File.exist?(dest) && !replace
      # Before read_capped!, so a refused save leaves the store exactly as it found it.
      if replace && expect_token.present?
        # The store must still hold what the token names, content and existence: a file deleted
        # behind the catalog must not be silently recreated when the caller named content.
        raise StaleContent, "#{rel.inspect} is gone since it was read" unless File.exist?(dest)
        # An unreadable destination (SMB/NFS ACLs) is FetchError, never a raw Errno that 500s.
        current = begin
          Digest::SHA256.file(dest).hexdigest
        rescue SystemCallError => e
          raise FetchError, "#{rel.inspect}: #{e.class} (#{e.message})"
        end
        raise StaleContent, "#{rel.inspect} changed since it was read" if current != expect_token
      end

      bytes = read_capped!(io)
      # Temp-then-rename, because a scan may be walking this directory and must never index a
      # half-written file. The temp lives in the destination's own directory so the rename is
      # atomic and cannot EXDEV across a submount.
      #
      # The Scanner skips TEMP_PREFIX at every depth; without that, a scan inside the write window
      # indexes the temp, which then vanishes unpairably and wedges every later scan (§14b). Use the
      # constant, never a copy of the string: two copies drift.
      tmp = dest.dirname.join("#{Library::Scanner::TEMP_PREFIX}#{SecureRandom.hex(8)}")
      begin
        # mkdir_p inside the begin: it is I/O against the same share, and outside the rescue its
        # raw Errno would escape as a 500.
        FileUtils.mkdir_p(dest.dirname)
        File.binwrite(tmp, bytes)
        File.rename(tmp, dest)
      rescue SystemCallError => e
        FileUtils.rm_f(tmp)
        # As in `read`: a full NAS, a permissions blip, an unmounted share are all retryable, and
        # none of them means "this file is gone".
        raise FetchError, "#{rel.inspect}: #{e.class} (#{e.message})"
      end

      # Stat the destination after the rename: that is the mtime the next scan compares against.
      st = File.stat(dest)
      attrs = { size: st.size, mtime: nanos(st), content_hash: Digest::SHA256.hexdigest(bytes) }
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

    # This backend is port_writable, so uploads go through #write; the presigned two-phase flow is
    # meaningless with no chunk store. Controllers gate those verbs on `syncable` before the call
    # (the 501 comes from that gate); these raises are for a caller that reaches the class directly,
    # and name the door that works. NotImplementedError stays unrescued (§14a).
    TWO_PHASE_MSG = "#{name} is port_writable -- uploads go through #write (bytes arrive in one " \
                    "request), not the sync engine's two-phase presigned flow".freeze

    def begin_upload(_user, name: nil, size: nil, manifest: nil, parent_node_id: nil,
                     node_id: nil, base_version_id: nil, mtime: nil, mode: nil)
      raise NotImplementedError, TWO_PHASE_MSG
    end

    def finalize_upload(_user, commit_id: nil, verify: true)
      raise NotImplementedError, TWO_PHASE_MSG
    end

    # Creates one directory `name` under `parent_node_id` (nil = library root). Uses write's guards
    # (leaf!, observable!, resolve_inside!), because skipping them re-opens the scan wedge: a live
    # node at a path no scan can pair. Idempotent: an existing live dir is returned. The directory is
    # created on disk, so the next scan reconciles the node by path and an empty folder survives.
    def mkdir(user, parent_node_id: nil, name: nil)
      leaf!(name)
      rel = join_rel(parent_dir_rel!(user, parent_node_id), name)
      observable!(rel)
      existing = user.nodes.present.find_by(kind: "dir", storage_path: rel)
      return stat(user, node_id: existing.node_id) if existing

      dest = resolve_inside!(rel)
      raise UnsupportedOperation, "#{rel.inspect} already exists as a file" if dest.exist? && !dest.directory?
      begin
        FileUtils.mkdir_p(dest)
      rescue SystemCallError => e
        raise FetchError, "#{rel.inspect}: #{e.class} (#{e.message})"
      end
      node = user.nodes.create!(
        node_id: SecureRandom.uuid, name:, kind: "dir", deleted: false,
        storage_path: rel, parent_node_id:, mtime: nanos(File.stat(dest))
      )
      stat(user, node_id: node.node_id)
    end

    # Moves the node into `.trash/<node_id>/<name>` and tombstones it, with everything live beneath
    # it when it is a folder. Keyed by node_id so two same-named deletes never collide.
    #
    # No transaction: File.rename is not transactional, so a rollback would restore the row while
    # leaving the file in `.trash`, the silent resurrection the ordering below exists to avoid.
    def delete(user, node_id: nil)
      node = live_node!(user, node_id)
      src = absolute_path(node) # read BEFORE the update nulls storage_path
      dest_dir = trash_dir(node.node_id)
      # What travels, captured before the rename (see the `update_all` below).
      travelling = user.nodes.present.where(node_id: FileLayer::Subtree.node_ids(user, node.node_id))
                       .pluck(:node_id)
      begin
        # mkdir_p inside the begin: it fails for the same transient reasons as the rename, and a raw
        # Errno outside the FetchError mapping would burn a preview to "failed" (see read's rescue).
        FileUtils.mkdir_p(dest_dir)
        File.rename(src, dest_dir.join(node.name))
      rescue Errno::EXDEV => e
        # Never fall back to copy+delete (§14a): that invents a half-state for an operation built on
        # an atomic rename. EXDEV is a configuration problem (a .trash symlinked elsewhere, a
        # submount) for the operator to fix, so say so and change nothing.
        discard_empty(dest_dir)
        raise FetchError, "#{node_id.inspect}: .trash is on a different filesystem (#{e.class}) " \
                          "— it must live under the library root"
      rescue SystemCallError => e
        # As in read and write: retryable, and none of these means "this file is gone".
        discard_empty(dest_dir)
        raise FetchError, "#{node_id.inspect}: #{e.class} (#{e.message})"
      end

      # Move, then tombstone (§14a). Tombstone-then-move would leave, if the move failed, a hidden
      # file the next scan silently resurrects by path. This order leaves, if the update fails, a
      # live node over absent bytes, which is loud.
      #
      # `deleted: true` keeps a UI delete out of the mass-deletion guard's numerator, which reads
      # only `present` rows.
      #
      # `storage_path: nil` releases the path: Reconciler#create_or_revive! revives a tombstone by
      # path, so one that kept it would hand a new, unrelated file the trashed node's id and every
      # attachment, BOM link and tag on it. `undelete` rebuilds the paths from the restored parents.
      #
      # The whole subtree in one `update_all`: the rename took every descendant's bytes, so every
      # row must follow (one left live is the silent wedge), and one statement cannot half-apply.
      #
      # Only `travelling`, the rows that were live: rewriting a scan tombstone would list a Restore
      # that cannot work, and rewriting an older trash entry would restart its grace period.
      # Captured before the rename, never re-read: a scan landing in between would scan-tombstone
      # the moved rows and a re-read of `present` would miss them.
      #
      # `trash_root_node_id` records the entry these rows went into, and `undelete` reads it back
      # through FileLayer::TrashMembership.
      user.nodes.where(node_id: travelling).update_all(deleted: true, storage_path: nil,
                                                       trash_root_node_id: node.node_id,
                                                       updated_at: Time.current)
      nil
    end

    # Renames and/or re-parents a node, keeping its node_id, which is the port's promise.
    #
    # Directories are allowed: their children's bytes stay observable at the new path, so the next
    # scan's move-pairing re-homes them with their node_ids intact (§14b). Only the moved row is
    # rewritten, so descendants keep a stale storage_path until that scan: their reads ENOENT
    # meanwhile, and one unreadable during the repair re-hash is re-created with a new node_id.
    # Both residuals are exactly what a rename in Finder produces, and are accepted. Cascading the
    # path rewrite to descendants would close both and is not done.
    #
    # No transaction: a rollback would restore the row while leaving the file moved.
    def move(user, node_id: nil, new_parent_node_id: nil, new_name: nil)
      leaf!(new_name)
      node = live_node!(user, node_id)
      src = absolute_path(node)
      rel = join_rel(parent_dir_rel!(user, new_parent_node_id), new_name)
      observable!(rel)
      dest = resolve_inside!(rel)
      # Refuse rather than replace: POSIX rename() would silently clobber, and the displaced file's
      # node would point at someone else's bytes. dest == src is not a clobber but a no-op move onto
      # the node's own name, which must stay legal on every backend.
      raise UnsupportedOperation, "#{rel.inspect} already exists" if dest != src && File.exist?(dest)

      begin
        # mkdir_p inside the begin, as in delete.
        FileUtils.mkdir_p(dest.dirname)
        File.rename(src, dest)
      rescue SystemCallError => e
        raise FetchError, "#{node_id.inspect}: #{e.class} (#{e.message})"
      end
      # `new_parent_node_id: nil` means the root, so a caller renaming in place must pass the
      # current parent_node_id; omitting it silently moves the file to the top of the library.
      node.update!(storage_path: rel, name: new_name, parent_node_id: new_parent_node_id)
      stat(user, node_id: node.node_id)
    end

    # Moves the bytes back out of `.trash` and revives the node: the inverse of `delete`.
    #
    # Move, then revive (§14a). Revive first and a failed move leaves a live node over bytes in
    # `.trash`, an unpairable ghost. Move first and a failed revive leaves the bytes at their real
    # path, which the next scan indexes (under a new node_id, but nothing is lost or hidden).
    #
    # A scan landing between the move and the revive creates a node for the path, and this update!
    # then raises RecordNotUnique. Accepted: every ordering that closes it opens the worse one above.
    def undelete(user, node_id: nil)
      # Not live_node!: this operates on a tombstone. `deleted: true` makes undeleting a live node a
      # clean NotFound.
      node = user.nodes.find_by(node_id:, deleted: true) ||
             raise(NotFound, "node #{node_id.inspect} is not in the trash")
      # Whether this row may be restored, or the refusal (FileLayer::TrashMembership): an orphan is
      # refused while its folder is in the trash (§14a). Restoring into a folder the scan tombstoned
      # stays allowed: mkdir_p recreates it and the next scan revives that dir node by its kept path.
      #
      # It must run before the bytes check: a row that went in with its folder has no `.trash` entry
      # of its own, so the bytes check would wrongly answer "purged" instead of "restore the folder".
      FileLayer::TrashMembership.restorable!(user, node)

      src = trash_dir(node.node_id).join(node.name)
      unless File.exist?(src)
        # An unmounted share makes the trashed bytes absent too, so ask the same question as #read
        # before answering the terminal NotFound.
        unless library_present?
          raise FetchError, "#{node_id.inspect}: the trashed bytes are missing and the library " \
                            "root looks unmounted"
        end
        # The library is there and the bytes are not: purged, or a member its folder's restore could
        # not bring back. Terminal.
        raise NotFound, "#{node_id.inspect}: its trashed bytes are gone (purged?)"
      end

      # Rebuilt from parent + name, because delete released storage_path. live: false, see
      # parent_dir_rel!.
      rel = join_rel(parent_dir_rel!(user, node.parent_node_id, live: false), node.name)
      # `rel` comes from the parent, so a parent at a skipped path would restore the file to a live
      # node no scan can pair (the skip-list wedge, §14b). Every writing path asks observable!.
      observable!(rel)
      dest = resolve_inside!(rel)
      if File.exist?(dest)
        raise UnsupportedOperation, "#{rel.inspect} is occupied — undelete must not clobber"
      end

      begin
        FileUtils.mkdir_p(dest.dirname) # inside the begin, as in move and delete
        File.rename(src, dest)
      rescue SystemCallError => e
        raise FetchError, "#{node_id.inspect}: #{e.class} (#{e.message})"
      end
      discard_empty(trash_dir(node.node_id))
      # Re-stat: mtime/size are what the next scan compares, and a stale pair forces a re-hash.
      st = File.stat(dest)
      node.update!(deleted: false, storage_path: rel, trash_root_node_id: nil, size: st.size, mtime: nanos(st))
      revive_members!(user, node)
      stat(user, node_id: node.node_id)
    end

    # Resolves a node's path, refusing anything that escapes the root. Public so the escape guard
    # can be exercised directly.
    #
    # A blank storage_path must never resolve to the library root (§14b): `root.join("")` is the
    # root, and #download would hand the whole directory to send_file. Reachable by data (a pathless
    # node carried over from another backend), not by a caller. There is no `allow_root:` option on
    # purpose: nothing legitimate resolves to the root.
    def absolute_path(node)
      rel = node.storage_path.to_s
      raise NotFound, "node #{node.node_id.inspect} has no storage_path" if rel.blank?
      resolve_inside!(rel)
    end

    private

    # Library::Scanner::TRASH_PREFIX, never a second ".trash" literal: the Scanner's skip and this
    # layout are one fact, and two copies is how the trash quietly starts getting indexed.
    def trash_dir(node_id) = root.join(Library::Scanner::TRASH_PREFIX, node_id)

    # Revives every member of a restored directory, rebuilding each path from its parent. This is
    # what makes a cascading delete undoable.
    #
    # The same rows, never new ones: every attachment, BOM line and tag is keyed on node_id, so
    # minting ids would look perfect while every project silently lost its files.
    #
    # Top-down, because a child's path is its parent's plus its name. TrashMembership.members
    # answers root-first; do not re-sort it.
    #
    # Only the rows that recorded this entry come back (a scan tombstone or a separately deleted row
    # did not). A member whose bytes did not come back stays tombstoned, never revived over absent
    # bytes, and is re-rooted by TrashMembership.release! so the folder's next delete cannot adopt
    # it. The release runs in `ensure`, so a revive that raises partway leaves no row naming a
    # folder that is back.
    def revive_members!(user, root)
      members = FileLayer::TrashMembership.members(user, root)
      revived = Set.new
      members.each do |child, beneath|
        rel = join_rel(root.storage_path, beneath)
        path = resolve_inside!(rel)
        next unless File.exist?(path)

        st = File.stat(path)
        child.update!(deleted: false, storage_path: rel, trash_root_node_id: nil, size: st.size, mtime: nanos(st))
        revived << child.node_id
      end
    ensure
      FileLayer::TrashMembership.release!(user, members, revived) if members && revived
    end

    # Undoes the entry dir when the move never landed. rmdir only removes an empty directory, so it
    # cannot take bytes with it.
    def discard_empty(dir)
      FileUtils.rmdir(dir)
    rescue SystemCallError
      nil # non-empty or already gone; the purge job sweeps it either way
    end

    # The escape guard for reads and writes alike: the resolved path must be strictly inside the
    # root. Neither door has a use for the root itself.
    def resolve_inside!(rel)
      base = root
      path = base.join(rel.to_s).expand_path
      # start_with?("#{base}/"), never start_with?(base): a sibling directory whose name merely
      # starts with the root's would otherwise pass.
      unless path.to_s.start_with?("#{base}/")
        raise NotFound, "path escapes the library root: #{rel.inspect}"
      end
      path
    end

    # `.` and `..` pass File.basename, so they are named explicitly; that is what keeps every `name`
    # value away from the escape guard.
    def leaf!(name)
      return unless name.blank? || File.basename(name.to_s) != name.to_s || %w[. ..].include?(name.to_s)
      raise NotFound, "#{name.inspect} is not a leaf name (the directory is parent_node_id's job)"
    end

    # The write path must never create a path the Scanner skips (§14b). `leaf!` cannot catch it:
    # `.trash` is a perfectly good leaf. A write there creates a live node no scan can pair, wedging
    # every later scan; and a `.trash` file breaks every delete in the library until removed by hand.
    #
    # The Scanner's skip-list and this guard are one fact, so they share the constants, never a copy
    # of the strings. Checked on `rel`, since the parent contributes segments too: `.trash` is
    # root-anchored and the temp prefix any-depth, matching the Scanner (a nested `cad/.trash` is
    # the user's own folder).
    def observable!(rel)
      segments = rel.to_s.split("/")
      # OS clutter is skipped by the observers, so it is unwritable for the same reason, using the
      # same Library::OsClutter predicate. Everything under `.git` is skipped too, and the `.git`
      # marker itself is refused although it is observed: git creates the real one, and a hand-made
      # one would silently switch off intake filing for that folder. `marker_prefix` is non-nil at
      # or beneath the marker, so one term covers both.
      return unless segments.first == Library::Scanner::TRASH_PREFIX ||
                    segments.any? { |s| s.start_with?(Library::Scanner::TEMP_PREFIX) } ||
                    Library::OsClutter.ignore?(rel) ||
                    Library::RepoMetadata.marker_prefix(rel).present?
      raise NotFound, "#{rel.inspect} is a reserved path the library scan does not index"
    end

    def join_rel(dir_rel, name) = dir_rel.blank? ? name.to_s : "#{dir_rel}/#{name}"

    # Blank means the root (join_rel turns a nil dir into a bare name), which is why the pathless
    # guard below matters.
    #
    # `live: false` admits tombstoned directories, for `undelete` alone: a folder the user removed
    # in Finder is scan-tombstoned with its path kept, and a file trashed out of it is still
    # restorable. mkdir_p recreates the folder and the next scan revives the same dir node. Writes
    # keep `live: true` on purpose: a new file into a deleted folder is a request to reconsider,
    # restoring one that was there is a request to undo.
    def parent_dir_rel!(user, parent_node_id, live: true)
      return nil if parent_node_id.blank?
      scope = live ? user.nodes.present : user.nodes
      parent = scope.find_by(node_id: parent_node_id, kind: "dir") ||
               raise(NotFound, "parent #{parent_node_id.inspect} is not a " \
                               "#{'live ' if live}directory")
      # Only data reaches this (a pathless dir carried over from another backend), but blank means
      # the root, so a pathless parent would silently relocate the file to the top of the library.
      raise NotFound, "parent #{parent_node_id.inspect} has no storage_path" if parent.storage_path.blank?
      parent.storage_path
    end

    # Reads the cap plus one byte: exactly MAX_BYTES cannot tell "at the cap" from "truncated at the
    # cap", so an oversize upload would be silently cut and stored as a valid-looking file.
    def read_capped!(io)
      bytes = io.read(MAX_BYTES + 1).to_s.b
      raise NotFound, "file exceeds #{MAX_BYTES} bytes" if bytes.bytesize > MAX_BYTES
      bytes
    end

    # The same formula as Library::Scanner#nanos, which the scan compares against. Must stay equal.
    def nanos(st) = st.mtime.to_i * 1_000_000_000 + st.mtime.nsec

    # Is the share mounted? An unmounted mount point is a real, readable, empty directory, so
    # emptiness is the signal (File.exist? is not enough). Dir.each_child stops at the first entry.
    #
    # Known limitation: a stale dotfile on the bare mount point reads as mounted. Dotfiles still
    # count, since a mounted share may hold only dotfiles. An st_dev mountpoint test would be exact,
    # but LIBRARY_PATH may be a subdirectory of the mount, where it would always say unmounted.
    def library_present?
      base = root
      return false unless base.directory?
      Dir.each_child(base.to_s) { return true }
      false
    rescue SystemCallError
      # Can't even list the root: definitely not a healthy library. Retryable.
      false
    end

    # A tombstoned node is gone on every backend. Duplicated per adapter rather than shared through
    # a base class, so no backend's assumptions leak into another's.
    def live_node!(user, node_id)
      user.nodes.present.find_by(node_id:) ||
        raise(NotFound, "node #{node_id.inspect} is deleted or does not exist")
    end

    # The one place a node becomes a FileInfo, shared by stat and stat_all so the browse and detail
    # views cannot answer differently about one file. S3 has its own copy; the read contract keeps
    # them equal.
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
  end
end
