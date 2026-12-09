module Files
  # The folders a model zip unpacks into.
  #
  # The server makes folders and the browser moves bytes. Upload reads the zip with JSZip
  # (lib/zip_bundle.js), asks #create for a folder map, uploads each entry through the ordinary
  # per-file doors, then posts Files::UnpackedFoldersController#create once. No zip byte reaches
  # Rails (§15).
  #
  # ModelsController#ensure_folders is the Import page's twin and differs on purpose: it builds
  # `Models/<slug>/` for a catalogue row it has just made; this builds where the Upload button saves
  # to and makes no row, leaving Model::Intake's shelves to catalogue the folder.
  class UnpacksController < ApplicationController
    # A bound on the mkdirs one request can ask for; dirs past it are left out (files fall back to the root).
    MAX_DIRS = 1000

    # POST /files/unpack_folder (JSON) { parent_node_id, name, dirs: [...] }
    #   -> 201 { folder_node_id, folder_url, folder_map: { "" => id, "sub/dir" => id } }
    def create
      parent = parent_dir
      return render(json: { error: "not_found" }, status: :not_found) if parent == :missing

      # A door that mints a leaf name asks both questions (§14b): syntax, then the library's own
      # namespace. A non-String (a JSON array) is refused, not stringified into a folder named `["a"]`.
      name = params.require(:name)
      return invalid_name(name) unless name.is_a?(String) && leaf_ok?(name)

      dest = destination(parent)
      # Asked again of the name that will be made: " 2" can push a 254-byte name past the limit.
      final = free_name(dest, name)
      return invalid_name(final) unless leaf_ok?(final)

      folder = current_user.create_library_folder!(parent_node_id: dest&.node_id, name: final)
      render json: { folder_node_id: folder.node_id, folder_url: files_path(folder: folder.node_id),
                     folder_map: folder_map(folder) }, status: :created
    rescue FileLayer::FetchError
      render json: { error: "fetch_error" }, status: :service_unavailable
    rescue FileLayer::NotFound, FileLayer::UnsupportedOperation => e
      render json: { error: e.message }, status: :unprocessable_entity
    end

    private

    # nil is the library root; :missing is an id that is not one of this user's live folders,
    # another user's included, which is a 404 and never a hint that the id exists.
    def parent_dir
      id = params[:parent_node_id].presence
      return nil if id.nil?

      current_user.nodes.present.find_by(node_id: id.to_s, kind: "dir") || :missing
    end

    def leaf_ok?(name)
      Node.valid_leaf_name?(name) && !Library::ReservedNames.reserved?(name)
    end

    def invalid_name(name)
      label = name.is_a?(String) ? name.inspect : "That"
      render json: { error: "#{label} is not a valid folder name" }, status: :unprocessable_entity
    end

    # At a project's own folder the zip goes to `models/`, the shelf the catalog reads
    # (Model::Intake::SHELVES), not where filing would send an STL: the maker's filing rules can send
    # `stl` elsewhere, where the folder would never be catalogued, and the project root is the
    # intake inbox (§14f), which moves files only. A project's subfolder is the maker's choice and is
    # used as it is. Outside `Projects/` the shelf above decides what the folder becomes.
    def destination(parent)
      return parent if parent.nil? || !current_user.projects.exists?(folder_node_id: parent.node_id)

      models = Project::Folders::ROLE_FOLDERS.fetch("model")
      current_user.create_library_folder!(parent_node_id: parent.node_id, name: models)
    end

    # A taken name gets a number, and "taken" is any live child: a file called `dragon` blocks a
    # folder called `dragon` on every backend. Case-folded, because a share on macOS or SMB is
    # case-insensitive and the mkdir would land on the existing folder. Not race-free, and accepted:
    # two unpacks of one zip at once can share a folder (create_child! finds or creates).
    def free_name(dest, name)
      taken = current_user.nodes.present.where(parent_node_id: dest&.node_id).pluck(:name).map(&:downcase).to_set
      return name unless taken.include?(name.downcase)

      (2..).each do |i|
        candidate = "#{name} #{i}"
        return candidate unless taken.include?(candidate.downcase)
      end
    end

    # { "" => folder, "sub/dir" => its node } for every requested dir. A dir with any segment that
    # could not be a folder name, or that starts with a dot, is left out, so its files fall back to
    # the root rather than failing the unpack. The dot rule is the importer's and zip_bundle.js's
    # clutter skip; leaf_ok? alone passes `.hidden`.
    def folder_map(folder)
      map = { "" => folder.node_id }
      Array(params[:dirs]).grep(String).reject(&:blank?).uniq.first(MAX_DIRS).each do |rel|
        segs = rel.split("/").reject(&:blank?)
        next if segs.empty? || !segs.all? { |s| leaf_ok?(s) && !s.start_with?(".") }

        leaf = segs.reduce(folder) do |dir, seg|
          current_user.create_library_folder!(parent_node_id: dir.node_id, name: seg)
        end
        map[rel] = leaf.node_id
      end
      map
    end
  end
end
