module Library
  # "Start over with this folder": forget everything the catalog learned from the old folder, for one
  # user, in one transaction. Never touches disk; this deletes rows. Run only by
  # Library::RootChangeJob, under the scan's semaphore and on share only, which then scans the new
  # folder.
  #
  # A row whose identity is a node is destroyed, a pointer that names one is nulled, and the maker's
  # own things (projects, tasks, build logs, inventory, BOMs, suppliers, locations, tags, releases,
  # import models) survive.
  #
  # Except the folders those things live in, which are re-linked by path. A project's folder, an
  # import model's folder and a release's repository are kept as scan tombstones (deleted,
  # `storage_path` kept, §14a), and their pointers left alone. The following scan revives each one
  # found at the same path with its old node_id (Reconciler#ensure_dirs), so the project stays
  # linked and discovery does not adopt a duplicate beside it. A kept folder's pins, notes and
  # attachments stay with it. A folder the new library lacks stays a tombstone, the state of a folder
  # deleted on disk, which never re-mints one; a nulled pointer would have minted a fresh folder on
  # the next upload. Every other pointer into a forgotten node is nulled.
  #
  # Three exceptions:
  #   - a BOM line that names a file takes the file's name as its part first: nulling alone leaves
  #     no target and `exactly_one_target` locks the row (§14d);
  #   - auto models are destroyed, dismissed ones too: the node_id a dismissal names is gone and can
  #     never be minted again;
  #   - release files and image blocks keep their dangling ids: a release file is history and renders
  #     "gone", and an image block already hides when its id resolves to nothing.
  #
  # Previews and notes are destroyed one by one, never bulk-deleted: their attachments (thumbnail
  # blob, rich text) are purged only through a record-level destroy.
  class Reset
    Result = Data.define(:nodes, :attachments, :previews, :models, :kept)

    def self.call(user) = new(user).call

    def initialize(user) = @user = user

    def call
      result = nil
      User.transaction do
        release_bom_lines!
        # First, so their folders are not kept: an auto model is the catalog's own and the next sweep
        # rebuilds it.
        models = @user.models.where(origin: "auto").to_a.each(&:destroy!).size
        kept = kept_folders
        attachments = @user.file_attachments.where.not(node_id: kept).delete_all
        @user.file_links.where.not(from_node_id: kept).or(@user.file_links.where.not(to_node_id: kept))
             .delete_all
        @user.pins.where.not(node_id: kept).delete_all
        @user.stack_exclusions.where.not(node_id: kept).delete_all
        @user.repo_edits.where.not(node_id: kept).delete_all
        AddonFile.where(addon_state_id: @user.addon_states.select(:id)).where.not(node_id: kept)
                        .delete_all
        @user.notes.where.not(node_id: kept).find_each(&:destroy!)
        previews = 0
        @user.previews.where.not(node_id: kept).find_each { |preview| preview.destroy!; previews += 1 }
        # Only import rows are left and only the intake writes `auto_node_id`, so it is already nil; nulling
        # it cannot collide with the partial unique index, which covers non-NULL values.
        @user.models.update_all(cover_node_id: nil, auto_node_id: nil)
        @user.models.where.not(folder_node_id: kept).update_all(folder_node_id: nil)
        @user.projects.update_all(cover_node_id: nil)
        @user.projects.where.not(folder_node_id: kept).update_all(folder_node_id: nil)
        @user.releases.where.not(repo_node_id: kept).update_all(repo_node_id: nil)
        @user.items.update_all(primary_node_id: nil)
        nodes = @user.nodes.where.not(node_id: kept).delete_all
        # Scan tombstones: deleted, path kept, no trash entry, no parent (the revive recomputes it from the
        # path). `updated_at` now, so the reapers' grace window starts at the reset.
        @user.nodes.where(node_id: kept).update_all(deleted: true, trash_root_node_id: nil, parent_node_id: nil,
                                                    updated_at: Time.current)
        @user.update_columns(library_scanned_at: nil, library_scan_refusal: nil)
        result = Result.new(nodes:, attachments:, previews:, models:, kept: kept.size)
      end
      Rails.logger.info("Library::Reset: user #{@user.id}: #{result.to_h}")
      result
    end

    private

    # The folders the maker's surviving records live in that a later scan can find again: a directory
    # with a path. Asked after the auto models are gone.
    def kept_folders
      ids = @user.projects.where.not(folder_node_id: [ nil, "" ]).pluck(:folder_node_id) +
            @user.models.where.not(folder_node_id: [ nil, "" ]).pluck(:folder_node_id) +
            @user.releases.where.not(repo_node_id: [ nil, "" ]).pluck(:repo_node_id)
      return [] if ids.empty?

      @user.nodes.where(node_id: ids.uniq, kind: "dir").where.not(storage_path: [ nil, "" ]).pluck(:node_id)
    end

    # Only a line with no other target takes the name: a second target would fail `exactly_one_target`
    # as surely as none. Blank counts as absent, as `present?` does there.
    def release_bom_lines!
      lines = @user.bom_lines.where.not(node_id: [ nil, "" ]).to_a
      return if lines.empty?

      names = @user.nodes.where(node_id: lines.map(&:node_id)).pluck(:node_id, :name).to_h
      lines.each do |line|
        if line.inventory_item_id.present? || line.part_name.present?
          line.update_columns(node_id: nil)
        else
          line.update_columns(node_id: nil, part_name: names[line.node_id] || "Missing file")
        end
      end
    end
  end
end
