module Projects
  # What the edit area's Publishing tab renders from, shared by its GET and by
  # ProjectsController#update's refusal.
  module PublishingTab
    private

    # What the tab reads beyond the project (see Projects::PublishingsController#show for why the path
    # comes from the tree). `@folders` is the folder's own subfolders, `[[node_id, name], …]`, for
    # the checklist of folders left off the public page; empty when there is no folder.
    def load_publishing
      id = @project.folder_node_id.presence
      tree = id && current_user.library_tree
      @folder_path = tree&.dir?(id) ? tree.path_for(id) : nil
      @folders = @folder_path ? @project.folder_listing(tree: tree).subfolders : []
    end
  end
end
