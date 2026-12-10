class Readme
  module Live
    # What the emitters read. Wraps what the page already loaded and fills gaps lazily, one memoised
    # query each, so a README holding every directive costs a constant number of queries
    # (page_query_budget_test.rb).
    #
    # `thumbs` is the page's ThumbnailMap (anything answering `thumb(id)` with something answering
    # `showable?`), or nil, in which case no non-photo picture is "ready" and ImageLine writes its
    # link form. Paths are string arithmetic over the listing's tree; the disk is never touched, so
    # `..` climbs to nothing rather than out of the folder.
    class Context
      attr_reader :project, :listing

      def initialize(project:, listing:, bom_lines: nil, tasks: nil, entries: nil, thumbs: nil)
        @project = project
        @listing = listing
        @bom_lines = bom_lines
        @tasks = tasks
        @entries = entries
        @thumbs = thumbs
      end

      # The project's owner. The library #node_name reads is theirs, whoever is looking at the page:
      # a visitor's README is rendered in the owner's name.
      def user = project.user

      def bom_lines
        @bom_lines ||= (bom = project.current_bom) ? bom.lines.includes(:inventory_item, :supplier).to_a : []
      end

      def tasks = @tasks ||= project.tasks.order(:position, :created_at).to_a

      def entries
        @entries ||= project.build_log_entries.includes(:rich_text_body).reorder(logged_at: :desc).to_a
      end

      # The listing's row for a node id, or nil when the node is not live inside this project's folder.
      def row(node_id) = listing.available? ? listing.row_for(node_id) : nil

      # A row's path relative to the project folder: "laser/box.lbrn2", or "README.md" at the root.
      # `listing.path_for` is the FULL library path of the row's directory, and the listing's own
      # path is the folder's.
      def relative_path(row)
        dir = listing.path_for(row.node)
        dir == listing.path ? row.node.name : "#{dir.delete_prefix("#{listing.path}/")}/#{row.node.name}"
      end

      # The rows a `files` argument names: the root's loose rows for ".", one nested Dir's own files
      # for "a/b", nil when nothing matches. The README's own row is left out: a table of files that
      # lists the file it sits in reads as a bug.
      def files_at(arg)
        return nil unless listing.available?

        rel = Pathname.new(arg.to_s).cleanpath.to_s
        return listing.loose.reject { |r| Readme::NAMES.include?(r.node.name) } if rel == "."
        return nil if rel.start_with?("/", "..")

        dirs = listing.tree
        found = nil
        rel.split("/").each do |segment|
          found = dirs.find { |d| d.name == segment } or return nil
          dirs = found.children
        end
        found.files
      end

      def thumb_ready?(node_id) = !!@thumbs&.thumb(node_id)&.showable?

      # The name of a node a BOM line points at outside this project's folder, or nil when it is not
      # live anywhere. One batched, memoised query, never a find per line (page_query_budget_test.rb).
      def node_name(node_id)
        @node_names ||= begin
          ids = bom_lines.filter_map(&:node_id).uniq.reject { |id| row(id) }
          ids.empty? ? {} : user.nodes.present.where(node_id: ids).pluck(:node_id, :name).to_h
        end
        @node_names[node_id]
      end
    end
  end
end
