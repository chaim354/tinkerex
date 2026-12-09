class Model::Intake
  # Repair for auto models a looser rule wrote. Model::Intake only ever inserts (which makes a
  # re-sweep free), so tightening the rule cannot remove rows the loose rule already wrote.
  #
  # Not folded into the sweep, deliberately: `file_attachments` has no column saying which door
  # wrote a row, so a sweep that deleted what its plan no longer claims would also delete hand
  # attaches, unattended, every run. This runs when asked, reports before it writes, and is safe
  # to re-run.
  #
  # It never touches the port or a library file: it deletes attachment rows and destroys catalog
  # rows only.
  class Prune
    # `detached` is [[model, count]] and `destroyed` is [model], so a dry run can name what it
    # would do rather than print a total the operator has to trust.
    Result = Data.define(:destroyed, :detached, :applied) do
      def attachments = detached.sum(&:last)
      def any? = destroyed.any? || detached.any?
    end

    # `apply:` defaults to false so the operator sees the list first.
    def self.for_user(user:, apply: false)
      # Folder models only. A one-file model's key is its file, so the sweep never gave it a second
      # attachment; anything else on it was attached by hand.
      autos = user.models.where(origin: "auto").where.not(folder_node_id: nil)
                  .includes(:file_attachments).to_a
      return Result.new(destroyed: [], detached: [], applied: apply) if autos.empty?

      # The sweep's own question, so three claimants: an import, a project row, and discovery by
      # position. An auto row over a `Projects/<x>` folder discovery has not adopted yet is listed
      # for destruction too, and destroyed rather than dismissed, so the next sweep recreates it if
      # the folder stops being discovery's.
      claimed = Model::Intake.claimed_folders(user, autos.map(&:auto_node_id))
      destroyed, keep = autos.partition { |m| claimed.include?(m.auto_node_id) }
      detached = stale_attachments(user, keep)

      if apply
        FileAttachment.where(id: detached.values.flatten.map(&:id)).delete_all
        destroyed.each(&:destroy!)
      end

      Result.new(destroyed:, detached: detached.map { |m, a| [ m, a.size ] }, applied: apply)
    end

    # What the current rule would not have attached, narrowed by two guards that protect rows this
    # repair has no business touching:
    #
    #   A tombstoned node is left alone. FileAttachment::Reaper owns those on a grace window, because
    #   an undelete brings the file back with the same node_id and every attachment is keyed on it
    #   (§14d). `classify` reads `.present`, so a tombstone would otherwise look like a file the rule
    #   no longer claims.
    #
    #   A node outside the model's folder that the current rule places in no model is left alone,
    #   because it may be a hand attach; nothing in the row says whose it is, so keeping it is the
    #   safe answer. (A file the sweep attached that later moved somewhere no model claims is
    #   therefore kept too: a known gap, model-intake.md "Not covered".)
    #   A node the rule places under another key is detached wherever it sits: a move keeps the
    #   node_id (§14b), so keeping it would leave one file in two models. A hand attach of another
    #   model's file is indistinguishable and is detached too; no screen makes one today.
    def self.stale_attachments(user, models)
      ids = models.flat_map { |m| m.file_attachments.map(&:node_id) }.uniq
      return {} if ids.empty?

      # Tombstones included, deliberately: with `.present` a tombstone would have no parent, so
      # `inside?` would protect it by accident and the liveness guard below would be untestable.
      rows    = user.nodes.where(node_id: ids).pluck(:node_id, :parent_node_id, :deleted)
      live    = rows.reject { |_, _, deleted| deleted }.map(&:first).to_set
      parents = rows.to_h { |id, parent, _| [ id, parent ] }
      tree    = Library::Tree.new(user)
      plan    = Model::Intake.classify(user)

      models.each_with_object({}) do |model, out|
        stale = model.file_attachments.reject do |att|
          # The key the current rule gives this file; nil when it places it in no model.
          owner = plan.owners[att.node_id]
          owner == model.auto_node_id ||
            !live.include?(att.node_id) ||
            (owner.nil? && !inside?(tree, parents[att.node_id], model.folder_node_id))
        end
        out[model] = stale if stale.any?
      end
    end
    private_class_method :stale_attachments

    # Nil is "not inside", not "everything". `ancestors_of` answers nil on a broken chain (§14k),
    # and the safe reading of "I cannot tell where this node lives" is to keep the row.
    def self.inside?(tree, parent_id, folder_id)
      return true if parent_id == folder_id

      (tree.ancestors_of(parent_id) || []).include?(folder_id)
    end
    private_class_method :inside?
  end
end
