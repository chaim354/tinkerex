module Models
  # The model page's assembly, shared by ModelsController#show and Models::PrintRunsController, which
  # re-renders the page with the composer open when it refuses a print. One copy, so the two doors
  # cannot drift about what the page needs. Both set @model before calling in.
  module Page
    extend ActiveSupport::Concern

    included do
      # The page's one live-node index: every surface on it must skip a tombstone.
      include PageNodes
      # The file page's own viewer chain, so the two pages agree about which viewer a file gets.
      include FileViewer
    end

    private

    # The pane: the live attachments, which pane opens (`requested` is `?file=`), and that pane's data.
    def load_model_stage(requested)
      # A file deleted from the library leaves this model too, as on the project page: the attachment
      # row outlives a tombstone, so every surface below reads only the live partition. The cover id
      # joins the union because it need not be an attachment.
      all_attachments = @model.file_attachments.order(:position).to_a
      @page_nodes = live_nodes_for(all_attachments.map(&:node_id) + [ @model.cover_node_id ])
      @attachments, missing = all_attachments.partition { |a| @page_nodes.key?(a.node_id) }
      # Not silent: the page says how many files left.
      @missing_attachment_count = missing.size
      @stage = stage_for(requested)
      # Only the Details pane pays for the hero, the 3D switcher and the print log.
      if @stage == :details
        load_details
      else
        @viewer = viewer_state_for(@stage)
      end
    end

    # The list on the left, as a folder tree. A frame request (the pane alone) skips it.
    def load_model_files
      @file_tree  = file_tree_for_model
      @file_count = count_files(@file_tree)
    end

    # Which pane opens: `?file=details`, or `?file=` naming one of this model's live attachments.
    # Anything else (foreign, tombstoned, a folder, garbage) gets the default, never an error: the
    # first live instructions attachment, else Details. Validated against the attachments, not the
    # tree, because the gallery can name an image outside the folder.
    def stage_for(requested)
      return :details if requested == "details"

      live = @attachments.index_by(&:node_id)
      return @page_nodes[requested] if requested.is_a?(String) && live.key?(requested)

      first = @attachments.find { |a| a.role == "instructions" }
      first ? @page_nodes[first.node_id] : :details
    end

    # What the Details pane and the hero read.
    def load_details
      @by_role = @attachments.group_by(&:role)
      @cover_att = @attachments.find { |a| a.node_id == @model.cover_node_id }
      # The cover and the gallery's non-inline images (a .heic renders as a thumbnail cell), never
      # the page's whole union: ThumbnailMap backfills every id it is handed, and nothing else here
      # paints a thumbnail. Budget pinned in page_nodes_test.rb.
      gallery = Array(@by_role["image"]).filter_map do |a|
        a.node_id unless FileAttachment.inline_image?(@page_nodes[a.node_id]&.name.to_s)
      end
      @covers = Previews::ThumbnailMap.for(current_user, ([ @model.cover_node_id ] + gallery).compact.uniq)
      # The hero's "View in 3D" switcher, defaulting to the cover file if it is viewable. Filtered by
      # extension, not role (FileAttachment::VIEWABLE_3D_EXTS says why), the same constant the file
      # page uses.
      #
      # The manifest travels on each option because the switcher swaps files. A 3MF costs one port
      # read per attachment on a cold cache (cached by content token); page_query_budget_test.rb does
      # not see that cost, because its fixture holds no 3MFs.
      @viewable_3d = @attachments.filter_map do |a|
        node = @page_nodes[a.node_id]
        ext = File.extname(node.name).downcase.delete(".")
        next unless FileAttachment::VIEWABLE_3D_EXTS.include?(ext)
        { node_id: a.node_id, name: node.name, format: ext,
          manifest: ThreeMfManifest.for(user: current_user, node:) }
      end
      @viewable_3d_default = @viewable_3d.find { |f| f[:node_id] == @model.cover_node_id } || @viewable_3d.first
      @print_runs = @model.print_runs.reorder(printed_on: :desc, id: :desc).to_a
      @printers, @materials = PrintRun.composer_choices(current_user)
      # The same object the folder strip renders, so the two offer the same projects.
      @project_choices = @model.project_choices_for(current_user)
    end

    # The model's folder subtree, or, when it has no folder, its live attachments flat. A one-file
    # model is keyed on a file node and has no folder by construction, so the fallback is ordinary.
    def file_tree_for_model
      return build_file_tree(@model.folder_node_id) if @model.folder_node_id.present?

      @attachments.map { |a| { file: @page_nodes[a.node_id] } }
    end

    # The folder's shape, the model's files. The walk (one query per depth level, scoped to
    # current_user) gives the nesting; `@attachments` says which files the model claims, which is
    # not every file beneath it (§14k). Reads the already-partitioned attachments, so no extra query.
    def build_file_tree(root_node_id)
      collected = []
      frontier  = [ root_node_id ]
      until frontier.empty?
        kids = current_user.nodes.present.where(parent_node_id: frontier).to_a
        collected.concat(kids)
        frontier = kids.reject(&:file?).map(&:node_id)
      end
      nest_tree(root_node_id, collected.group_by(&:parent_node_id), @attachments.map(&:node_id).to_set)
    end

    # Dirs first, then alphabetical. A directory with nothing claimed under it is dropped, so no
    # folder opens onto nothing; the recursion collapses empty branches from the leaves up.
    def nest_tree(parent_node_id, by_parent, claimed)
      (by_parent[parent_node_id] || [])
        .sort_by { |n| [ n.file? ? 1 : 0, n.name.to_s.downcase ] }
        .filter_map do |n|
          if n.file?
            { file: n } if claimed.include?(n.node_id)
          else
            children = nest_tree(n.node_id, by_parent, claimed)
            { dir: n, children: } if children.any?
          end
        end
    end

    def count_files(tree)
      tree.sum { |item| item[:file] ? 1 : count_files(item[:children]) }
    end
  end
end
