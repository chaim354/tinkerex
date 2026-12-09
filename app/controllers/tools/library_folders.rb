module Tools
  # Shared "save into which library folder?" helpers for addon controllers; private helpers for the
  # including controller.
  module LibraryFolders
    ROOT_LABEL = "/ (library root)".freeze

    private

    # One index of this user's live dirs per request, shared by both label derivations, so their
    # cost is constant in folder depth (library_folders_test.rb asserts constancy, not a number,
    # §14e) and the two cannot give different answers. Library::Tree owns the walk and its cycle
    # guard (docs/invariants/model-intake.md).
    def library_tree = @library_tree ||= current_user.library_tree

    # The human path of one folder ("/Projects/harbor"), for the chooser's trigger button.
    def folder_path_label(node_id)
      return ROOT_LABEL if node_id.blank?

      folder_label(node_id)
    end

    # The one lenient spelling of a folder's label, used by both methods so they cannot drift.
    #
    # `path_for` answers nil for an unresolvable chain, which a sweep must skip. This surface must
    # not skip it, since a folder missing from the picker cannot be saved into, so it degrades to the
    # bare leaf. Never ROOT_LABEL for a real folder: a live node id under "/ (library root)" is wrong
    # in the direction that looks like it worked. ROOT_LABEL is only for an id naming no folder of
    # this user's, the same fallback chosen_parent_node_id makes.
    def folder_label(node_id)
      path = library_tree.path_for(node_id)
      return "/#{path}" if path.present?

      name = library_tree.name_of(node_id)
      name ? "/#{name}" : ROOT_LABEL
    end

    # The folder the user picked to save into, or nil (the library root). Scoped to the user's own
    # live dirs, so a forged or foreign node_id cannot write into someone else's tree and a stale or
    # blank one falls back to root.
    def chosen_parent_node_id
      id = params[:parent_node_id].presence
      return nil unless id

      current_user.nodes.present.find_by(node_id: id, kind: "dir")&.node_id
    end

    # Existing folders for the "save to" picker, as [label, node_id] pairs with the root first. Only
    # folders that already exist. Paths are built in Ruby from one pluck rather than a recursive CTE,
    # to stay SQLite/Postgres-agnostic.
    #
    # The wire shape is frozen: [[ROOT_LABEL, ""], ["/a/b", id], …], sorted by label, root first.
    # `data-addon-folders-value` is pinned for the life of api_version "1"
    # (docs/invariants/addons.md); a change breaks published bundles against a green suite here.
    def folder_options
      folders = library_tree.dir_ids.map { |nid| [ folder_label(nid), nid ] }.sort_by(&:first)
      [ [ ROOT_LABEL, "" ] ] + folders
    end
  end
end
