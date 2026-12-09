module Projects
  # What the edit area's Publishing tab renders from, shared by the two controllers that render it:
  # Projects::PublishingsController#show (the GET) and ProjectsController#update (its refusal).
  module PublishingTab
    private

    # What the Publishing tab reads beyond the project — Projects::PublishingsController#show's own
    # comment says why it is the tree's path — loaded by both renders of the tab: the GET, and
    # #update's refusal.
    def load_publishing
      id = @project.folder_node_id.presence
      tree = id && Maker::LibraryTree.new(current_user)
      @folder_path = tree&.dir?(id) ? tree.path_for(id) : nil
    end
  end
end
