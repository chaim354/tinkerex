class Readme
  module Live
    # `image <node_id> [caption]`: one project file by identity, so a rename follows. The caption
    # defaults to the file's name.
    #
    # The one place the file and the page differ. A picture (Live.picture?) is an image in both.
    # Any other file is a link in the file (an image tag whose source is an STL is a broken picture
    # on GitHub), and on the page an image of its thumbnail once one is ready, the link form until
    # then.
    module ImageLine
      def self.call(args, context:, mode:)
        node_id, caption = args.to_s.split(/\s+/, 2)
        raise BadArgs, "image needs a node id" if node_id.blank?

        row = context.row(node_id)
        return Live.note("This file is no longer in the project.") if row.nil?

        text = caption.presence || row.node.name
        path = context.relative_path(row)
        picture = Live.picture?(row.node.name) || (mode == :page && context.thumb_ready?(node_id))
        picture ? Live.image(text, path) : Live.link(text, path)
      end
    end
  end
end
