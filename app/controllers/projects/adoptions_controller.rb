module Projects
  # Adopt in place: a live directory node anywhere in the library becomes a project. One `projects`
  # row whose folder_node_id points at that node, and nothing else: no mkdir, no move, no rename.
  #
  # A second door onto Project::Discovery's concept, not a sweep, so it shares discovery's name rule
  # (.adoptable_name?) and its can't-fail slug (User#available_project_slug): an unusual or
  # colliding folder name must not raise at the user. Everything downstream resolves the folder
  # from folder_node_id, never from a path rebuilt from the slug (§14f), so nothing else needs to
  # know.
  #
  # Refusals run cheapest first, create nothing, and each names the action that would work instead.
  #
  # Known gap: two adoptions at once of folders with the same name can both pass
  # User#available_project_slug, and the loser raises RecordNotUnique on (user_id, slug), a 500. The
  # fix is a bounded retry around the create. The same race on one folder is handled in #create.
  class AdoptionsController < ApplicationController
    def create
      node_id = params[:node_id].to_s.presence
      return refuse(nil, "Pick a folder first.") if node_id.nil?

      # A file, a tombstone, another user's node and a typo get one answer on purpose: telling them
      # apart would disclose that an id exists.
      node = current_user.nodes.present.find_by(node_id:, kind: "dir")
      return refuse(nil, "That folder isn't in your library.") unless node

      refusal = refusal_for(node)
      return refusal if refusal

      project = begin
        adopt!(node)
      rescue ActiveRecord::RecordNotUnique
        # Two adoptions of one folder: the unique index on (user_id, folder_node_id) refuses the
        # loser, and a second look finds the winner and redirects onto it. The slug race still
        # raises, because #refusal_for has nothing to say about it.
        return (refusal_for(node) || raise)
      end
      redirect_to project_path(project), notice: adopted_notice(node, project, @model_delisted)
    end

    private

    # Returns a performed redirect or nil.
    def refusal_for(node)
      unless Project.adoptable_name?(node.name)
        return refuse(node, "A folder whose name starts with a dot can't be a project.")
      end

      # `Projects/` itself: it would hold every other project's folder and, by claiming the root,
      # silently switch discovery off.
      if node.parent_node_id.nil? && node.name == Project::Folders::ROOT
        return refuse(node, "#{Project::Folders::ROOT} is where project folders live — " \
                            "pick one of the folders inside it.")
      end

      claim = claim_on(node)
      return claim if claim

      # Strictly inside a working tree. #root_for starts at the node's parent, so a repository root
      # itself is adoptable; a subfolder is refused because its README and history sit outside it.
      root = Library::WorkingTree.new(current_user).root_for(node)
      if root
        return refuse(node, "“#{node.name}” is inside the git repository “#{root.name}”. " \
                            "Make the repository's own folder the project instead.")
      end

      nil
    end

    # One tree answers three questions: is this folder a project, is it inside one, and does it
    # contain one. The third cannot be seen by walking up, so each claimed folder's chain is walked
    # too, in memory over one pluck rather than a query per project.
    #
    # Unscoped on status, like Project::Discovery#adoptable: an archived project still claims its
    # folder, and the row is the memory. Filtering archived rows out brings a dismissed folder back.
    def claim_on(node)
      tree  = current_user.library_tree
      chain = tree.ancestors_of(node.node_id)
      # nil is an unresolvable or cyclic chain; refuse rather than adopt into a tree we cannot describe.
      if chain.nil?
        return refuse(node, "That folder's place in the library can't be resolved right now — " \
                            "rescan the library and try again.")
      end

      names = current_user.projects.where.not(folder_node_id: nil)
                          .pluck(:folder_node_id, :name).to_h
      return nil if names.empty?

      if names.key?(node.node_id)
        own = current_user.projects.find_by(folder_node_id: node.node_id)
        return redirect_to project_path(own),
                           alert: "“#{node.name}” is already the folder for #{own.name}."
      end

      if (ancestor = chain.compact.find { |id| names.key?(id) })
        return refuse(node, "“#{node.name}” is inside #{names[ancestor]}'s folder, so its files " \
                            "already belong to that project.")
      end

      if (contained = contained_project(tree, names, node))
        return refuse(node, "“#{node.name}” contains #{contained}'s folder — a project can't " \
                            "hold another project's folder.")
      end

      nil
    end

    # Strictly inside: `.drop(1)` says so, so this does not depend on the "already a project" branch
    # running first. A nil chain means "not inside", not "everything": one stale project row must not
    # refuse every adoption in the library.
    def contained_project(tree, names, node)
      names.each do |folder_id, project_name|
        return project_name if (tree.ancestors_of(folder_id) || []).drop(1).include?(node.node_id)
      end
      nil
    end

    def adopt!(node)
      project = nil
      ActiveRecord::Base.transaction do
        project = current_user.projects.create!(
          # Named for the folder, verbatim, as discovery names one. The slug may diverge from the
          # name forever (§14f).
          name: node.name,
          slug: current_user.available_project_slug(from: node.name),
          status: "planning",
          folder_node_id: node.node_id,
          # nil on purpose: the maker made this, so it is never "new to you".
          discovered_at: nil,
          # Off on purpose: adopting a folder says what it is, not that it should be rearranged.
          # Left on, the sweep would move its files unasked (§14f). The flash tells the maker where
          # to turn it on.
          autofile: false,
          kind: Project::Kind.suggest_for(user: current_user, folder_node_id: node.node_id)
        )
        @model_delisted = destroy_auto_model(node)
      end
      project
    end

    # The auto model this folder had already become, destroyed so the folder is not a project and a
    # model at once. Destroyed, not dismissed: Model::Intake::Prune destroys this same row, and a
    # dismissal is irreversible (docs/invariants/model-intake.md), so the folder would stay
    # uncataloguable after the project let it go. Its attachments go through `dependent: :destroy`;
    # no library file is touched.
    #
    # Auto only: nothing recreates an import-origin model, so destroying one would be an
    # unrecoverable deletion. Keyed on `auto_node_id` (the sweep's identity, uniquely indexed), not
    # `folder_node_id`, which answers a different question and only sometimes equals it.
    #
    # Returns whether a listed (undismissed) model went away, which is all the flash may mention.
    def destroy_auto_model(node)
      model = current_user.models.find_by(origin: "auto", auto_node_id: node.node_id)
      return false unless model

      listed = model.dismissed_at.nil?
      model.destroy!
      listed
    end

    # A flash is escaped text and cannot link, so the sentence names where the filing switch is.
    def adopted_notice(node, _project, delisted)
      sentences = [ "Made “#{node.name}” a project — its files stay where they are, and " \
                    "automatic filing is off, so nothing moves (turn it on under Edit project)." ]
      sentences << "It is no longer listed as a model." if delisted
      sentences.join(" ")
    end

    # Back to the folder the maker was looking at. With no resolved node, the library root, rather
    # than echoing an unresolved param into a URL.
    def refuse(node, message)
      redirect_to files_path(folder: node&.node_id), alert: message
    end
  end
end
