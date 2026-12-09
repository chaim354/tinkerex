module Files
  # Create an empty text file in the folder the user is looking at, then hand them the editor. The
  # bytes go through the port like every other write (§15), so the shared save carries the clobber
  # refusal, the preview enqueue and the node-reuse rule.
  #
  # `repo_root_node_id:` is not passed on purpose: the save records a pending git edit only when a
  # repo root is named, so a file created here gets none without any branch in this door.
  class TextFilesController < ApplicationController
    def new
      @parent_node_id = params[:parent_node_id].presence
      describe_folder
    end

    def create
      @parent_node_id = params[:parent_node_id].presence
      # Read before the write so every refusal below re-renders the form with the folder named.
      describe_folder
      name = params[:name].to_s.strip
      # Both halves of the door check (§14b): syntax, then the library's own namespace (.trash,
      # .maker-tmp-*, .git, OS clutter). A door that skips either can mint "../../escape.txt".
      unless Node.valid_leaf_name?(name) && !Library::ReservedNames.reserved?(name)
        return refuse(:unprocessable_entity,
                      "#{name.presence || "That"} is not a name this library can use.")
      end

      result = current_user.save_library_file(node: nil, parent_node_id: @parent_node_id,
                                              name:, body: "", base_token: nil, repo_root_node_id: nil)
      return refuse(result.status, result.error) unless result.ok

      redirect_to file_path(result.node_id), notice: "Created #{name}."
    rescue FileLayer::UnsupportedOperation
      # The clobber refusal, which the save raises unchanged: a taken name is this door's sentence to
      # word, never the port's message. Un-rescued it is a 500 on an ordinary typo.
      refuse(:unprocessable_entity, "A file named #{name} is already in this folder. Choose another name.")
    rescue FileLayer::FetchError
      # §14a: an unmounted share is retryable, not "your file is gone".
      refuse(:service_unavailable, FilesController::UNREACHABLE)
    rescue FileLayer::NotFound
      # The parent went away between opening the form and submitting it (another tab's Delete, a
      # changelog pull, a scan). NotFound is a sibling of the two classes above, not a subclass, and
      # this controller inherits no rescue_from, so without this arm it is a 500 and the typed name is
      # lost. The port's message names a node id, so the sentence is the door's.
      refuse(:not_found, "That folder is no longer here. It may have been moved or deleted.")
    end

    private

    # `flash.now`, not `render ..., alert:`: `render` has no `:alert` option and drops it silently,
    # so the page would say nothing about why.
    def refuse(status, message)
      flash.now[:alert] = message
      render :new, status:
    end

    # Where the file will go, for the form to say: the label in the chooser's spelling and the
    # breadcrumb's folders. A folder that is gone reads "Choose a folder", never the root: the label
    # must not disagree with the value in the direction that looks like it worked.
    def describe_folder
      tree = current_user.library_tree
      # nil for an id that is not a live folder, "" for the root (no id), the path otherwise.
      path = tree.path_for(@parent_node_id)
      @folder_label =
        if path.nil? then "Choose a folder"
        elsif path.empty? then "/ (library root)"
        else "/#{path}"
        end
      # ancestors_of runs nearest-first and ends with nil for the root; the crumb runs root-first.
      ids = path.present? ? tree.ancestors_of(@parent_node_id).compact.reverse : []
      @folder_crumbs = ids.map do |id|
        Library::Tree::Entry.new(node_id: id, parent_node_id: tree.parent_of(id), name: tree.name_of(id))
      end
    end
  end
end
