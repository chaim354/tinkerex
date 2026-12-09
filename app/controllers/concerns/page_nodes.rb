# The live-node index for a page of library nodes: one query over every node id the page will
# render, read by every consumer on it, so no surface decides liveness on its own. Attachment rows
# outlive their files, because Library::Reconciler tombstones rather than destroys.
#
# Liveness is `user.nodes.present`, never the port. Do not derive it from `stat_all` because
# ThumbnailMap already stats the same ids: that rescues FetchError to {}, so an unmounted NAS would
# hide every attachment and tell the user they are gone. Pinned by page_nodes_test.rb.
module PageNodes
  extend ActiveSupport::Concern

  private

  # { node_id => Node } for the live nodes among `node_ids`; an absent key means tombstoned or gone.
  # Callers partition on it rather than dereferencing with `&.`, because a `&.name` that renders an
  # empty title is how a dead row keeps its tile.
  def live_nodes_for(node_ids)
    ids = node_ids.compact.uniq
    return {} if ids.empty?

    current_user.nodes.present.where(node_id: ids).index_by(&:node_id)
  end
end
