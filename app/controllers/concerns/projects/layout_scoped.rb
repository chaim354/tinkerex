module Projects
  # What the panels door and the drawer's conversions (Projects::LayoutTextsController and
  # Projects::LayoutDraftsController) share: the owner's project by slug, its listing, and the one
  # document built over them. Shared so a folder key cannot exist for one door
  # and not the other.
  #
  # Not memoized past one request: the panels door writes the column and may read the layout back.
  #
  # Named `current_layout`, not `layout`, because `layout` is ActionController's own renderer setting.
  module LayoutScoped
    extend ActiveSupport::Concern

    included do
      before_action :set_project
    end

    private

    def set_project
      @project = current_user.projects.find_by!(slug: params[:project_id])
      # Includes files, because the document names an image block by its path under the folder.
      @listing = @project.folder_listing
    end

    # One read for two uses: the layout's `blocks:` pairs and the document's block rows must come
    # from the same array. Read twice, a block created in between would reach the layout with no
    # kind, and `render "projects/#{key}"` with a `block:` key.
    def blocks = @blocks ||= @project.blocks.to_a

    def current_layout
      @project.panel_layout(folders: @listing.panel_folders, blocks: blocks.map { |b| [ b.key, b.kind ] },
                            root_repo: @listing.root_repo?)
    end

    # The folder's image files by path relative to the folder: what an image block or the cover may
    # name. The path comes off `path_index`, never rebuilt here, because that is the listing's one
    # definition of a row's library path and a second spelling would let export and resolution drift.
    def folder_images
      prefix = "#{@listing.path}/"
      images = @listing.all_rows.select { |row| row.role == "image" }.map(&:node_id).to_set
      @listing.path_index.filter_map { |path, id| [ id, path.delete_prefix(prefix) ] if images.include?(id) }.to_h
    end

    def document
      # The description and the cover come off the row (Project::Page#layout_document).
      @project.layout_document(current_layout, @listing.tree.to_h { |dir| [ dir.node_id, dir.name ] },
                               blocks: blocks, images: folder_images, files: @listing.folder_file_paths)
    end

    def kind_label = @project.kind_label

    # The draft the drawer's two conversions read. A String from a form field or Parameters from a
    # JSON post; both must work. A missing draft answers nil rather than raising, and #from_draft
    # already refuses nil.
    def parsed_draft
      raw = params[:draft]
      return JSON.parse(raw) if raw.is_a?(String)

      raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : nil
    rescue JSON::ParserError
      nil
    end
  end
end
