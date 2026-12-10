# Rewriting (or creating) a library file in place from the server, shared by every door that does
# it: text saves, a README save, a new text file, and a rebuilt .xlsx. `body` goes down as bytes,
# whatever the file holds. What must not drift between the doors lives here (§14d):
#
#   * The stale check. If the content token moved since the caller rendered, the save would
#     silently discard whatever moved it: 409, never a write. On share and s3 it asks the catalog
#     (`stat`) and then the store: the write carries `expect_token:`, and the adapter compares the
#     store's own identity, refusing with FileLayer::StaleContent if it moved or vanished. The
#     catalog alone cannot see a desktop edit the scan has not observed yet. Both halves answer the
#     same STALE refusal. On chunk_remote there is no second arm and none is wanted: the upload
#     carries a base version and the sync server records a conflict instead of overwriting.
#   * `replace: true`, which reuses the node. Delete-then-create would orphan every attachment,
#     BOM line and tag with nothing erroring (§14a, docs/invariants/git-editing.md).
#   * The pending git edit, recorded only when the caller named a repo root and the backend holds
#     the working tree (`local_worktree?`). The `present?` term is what lets the doors stay
#     branchless; drop it and the column's NOT NULL turns an ordinary save into a 500.
#   * The preview re-enqueue: a save invalidates the thumbnail. Best-effort: an unreachable
#     library leaves `content_token` nil rather than failing a save that reached the store.
#
# Deliberately not here: the size cap and the FetchError -> 503 mapping, which belong to the door
# (§14a maps FetchError once, at the controller). FileLayer errors reach the caller unchanged,
# including the clobber refusal a create hits on a taken name. That refusal and the stale check
# are two halves of one race ("a file appeared while the maker was typing"); both refuse, neither
# writes.
class Node::TextSave
  Result = Data.define(:ok, :status, :error, :content_token, :node_id)

  STALE = "This file changed since you opened it. Reload to see the current version.".freeze
  REMOVED = "This file was removed since you opened it. Reload to see the current state.".freeze

  # node: the live Node being rewritten, or nil to CREATE `name` under `parent_node_id`. `user:`
  # is named beside it because a create has no node to read one from.
  def self.save(user:, node:, parent_node_id:, name:, body:, base_token:, repo_root_node_id: nil)
    if node
      info = FileLayer.current.stat(user, node_id: node.node_id)
      return refusal(STALE) if info&.content_token.to_s != base_token.to_s
    elsif base_token.present?
      # A create that carries a token is a save against a file that has since gone. Refused rather
      # than recreated: the maker has not seen that it went, and recreating it would quietly undo
      # whatever removed it. This arm sees a removal only once the catalog has: before that the row
      # is still live and the save takes the branch above, where on share and s3 the store half
      # refuses the vanished file as STALE.
      return refusal(REMOVED)
    end

    # The store half of the stale check. Rescue StaleContent only, never its parent: a clobber
    # (UnsupportedOperation) on create belongs to the door, and rescuing it here would report STALE
    # about a file the maker never opened. Scoped to the write, not the method: after this call the
    # bytes are on the store, and a later refusal would misreport a save that happened.
    node_id =
      begin
        Addons::LibraryOutput.write_bytes!(
          user, parent_node_id: node ? node.parent_node_id : parent_node_id,
          name: node ? node.name : name, bytes: body.to_s.b, replace: node.present?,
          expect_token: base_token
        )
      rescue FileLayer::StaleContent
        return refusal(STALE)
      end
    RepoEdit.record!(user:, repo_root_node_id:, node_id:) if
      repo_root_node_id.present? && FileLayer.current.capabilities.local_worktree?

    # The token the write just minted, with the thumbnail re-enqueued against it; nil when the
    # library can no longer answer for the node.
    token = Addons::LibraryOutput.enqueue_preview(user, node_id, node ? node.name : name)
    Result.new(ok: true, status: :ok, error: nil, node_id:, content_token: token)
  end

  def self.refusal(message) = Result.new(ok: false, status: :conflict, error: message,
                                         content_token: nil, node_id: nil)
  private_class_method :refusal
end
