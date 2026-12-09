# An in-memory index of one user's live directory nodes, built with one pluck, so that asking "the
# nearest shelf above this file" for every file in a sweep costs a constant number of queries
# rather than one per level per file. Reads the `nodes` catalog only, never the port.
class Library::Tree
  Entry = Data.define(:node_id, :parent_node_id, :name)

  def initialize(user)
    rows = user.nodes.present.where(kind: "dir")
               .pluck(:node_id, :parent_node_id, :name)
    @dirs = rows.to_h { |id, parent, name| [ id, Entry.new(node_id: id, parent_node_id: parent, name:) ] }
    @paths = {}
  end

  # Every live dir the user owns, so a caller holding a tree needs no second pluck of the same rows.
  def dir_ids = @dirs.keys

  # The dir Entries directly under one dir (nil = the library root), grouped once from the
  # constructor's rows; a query per level is what this class exists to avoid. Unsorted.
  def children_of(node_id)
    @children ||= @dirs.values.group_by(&:parent_node_id)
    @children.fetch(node_id, [])
  end

  # "" for the library root (node_id nil). nil when the chain is broken (a tombstoned or missing
  # ancestor, or a cycle). nil is an answer, not an error: a sweep must skip an unresolvable node,
  # not abort.
  #
  # Memoized, and the memo's shape matters: resolve the whole chain first, then write every visited
  # id at once, never per hop. A per-hop write caches a partial prefix, so a folder whose
  # grandparent is tombstoned would read back as a top-level folder that does not exist.
  def path_for(node_id)
    return @paths[node_id] if @paths.key?(node_id)

    segments = []
    visited  = []
    broken   = false
    each_ancestor(node_id) do |entry|
      # Both callers must check the sentinel. Here an unchecked `:broken` answers `.name` (Ruby 3+) and
      # becomes a plausible path segment, a silently wrong path.
      if entry == :broken
        broken = true
        next
      end

      visited << entry.node_id
      segments.unshift(entry.name)
    end

    if broken
      visited.each { |id| @paths[id] = nil }
      return @paths[node_id] = nil
    end

    # visited is nearest-first and segments furthest-first, so the i-th visited id owns the first
    # (size - i) segments: its own path, not the leaf's.
    visited.each_with_index { |id, i| @paths[id] = segments.first(segments.size - i).join("/") }
    @paths[node_id] = segments.join("/")
  end

  # Nearest-first, ending with nil for the library root: ["d-parts", "d-enc", "d-models", nil].
  # An unresolvable chain answers nil, for the same reason path_for does.
  def ancestors_of(node_id)
    out = []
    each_ancestor(node_id) do |entry|
      return nil if entry == :broken

      out << entry.node_id
    end
    out << nil
    out
  end

  def dir?(node_id) = @dirs.key?(node_id)

  # The leaf name of one dir, nil for an id this index does not hold. For a caller that must label a
  # folder even when its chain is broken; nil tells it "not a folder of this user's at all".
  def name_of(node_id) = @dirs[node_id]&.name

  # The parent of one dir: nil at the library root and for an id this index does not hold. For a
  # walk that must stop at a known dir rather than reach the root, since #ancestors_of answers nil
  # when any ancestor up to the root is missing.
  def parent_of(node_id) = @dirs[node_id]&.parent_node_id

  private

  # Climbs parent_node_id, yielding each dir Entry nearest-first, stopping at the root. Yields :broken
  # once instead on a missing dir or a revisited node: a cycle is representable in a row set, and an
  # unguarded walk would hang the sweep.
  def each_ancestor(node_id)
    seen = Set.new
    current = node_id
    while current
      return yield(:broken) if seen.include?(current)

      seen << current
      entry = @dirs[current]
      return yield(:broken) unless entry

      yield entry
      current = entry.parent_node_id
    end
  end
end
