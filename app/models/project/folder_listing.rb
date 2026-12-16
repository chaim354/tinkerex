# What a project's folder holds: the read-only half of "the folder is the truth".
#
# Resolves the folder from `folder_node_id` and nothing else. It never calls
# Project#ensure_library_folder!, because looking at a folder must not mkdir one; a project with
# no live folder lists nothing and answers `available? == false`.
#
# The walk is in memory over one pluck of the user's dirs, then one GROUP BY count and one files
# query, so the cost is constant in files and folders (page_query_budget_test.rb pins it).
#
# FILE_CAP is shared between folders, never spent in name order across the whole folder, or a
# folder whose files sort late gets none of the budget and reads as empty. #allocate splits it at
# every level with `.share`, and each Dir's `hidden_count` lets a panel count what the folder
# really holds. Once the page names the folders on screen (#shown!), only their files share it.
#
# A dir is skipped when it is dot-prefixed or build output (Library::BuildOutput), the display
# rules Node.visible_entries applies (never a scan skip, §14b). A dir with a `.git` marker child is
# a working tree: flagged but entered, since the catalog holds a repo's files on every backend.
#
# Sections are the real subfolders on disk, not a role derived from the filename. `#tree` nests
# the direct subfolders; `#loose` is the folder's own root files, the sweep's inbox. The extension
# map (Project::Folders / FilingRule::Lookup) is read only by the sweep, never here.
#
# Backups are the one exception to "a section is a real subfolder": a LightBurn/MillMage rescue
# copy stays where it is on disk but is diverted into the flat `#backups` list, so the panel can
# fold them into one closed section.
#
# `Row#section` is the display path relative to this folder, "" for a loose row, computed once
# while building the tree. `#path_for` answers for a node outside the folder from the same tree.
#
# A page's Files section asks a second question of the same walk (#file_groups, #newest_by_group):
# each depth-one folder's newest files, ranked in one windowed query. It never loads the
# name-ordered rows, so it is cut by its own share of FILE_CAP, not by theirs.
class Project::FolderListing
  FILE_CAP = 300   # tiles the panel will render; the rest is a count and a link to the folder
  DIR_CAP  = 500   # dirs the walk will enter; bounds the IN (...) list on SQLite

  # One tile/row. `attachment` is nil for a folder file (the folder is the relation); a Linked row
  # (attached but living outside the folder) carries its row so the tile can offer Detach and
  # Move-into-project. `linked` is the folder test, not the row's presence. `section` is a display
  # path relative to this folder ("" reads as "Loose"), or the caller's value for a Linked row.
  Row = Data.define(:node, :attachment, :linked, :section) do
    def node_id = node.node_id
    def role = FileAttachment.role_for(node.name)
    def backup? = FileAttachment.backup?(node.name)
    def linked? = linked
  end

  # One real subfolder, nested. `path` is the full library path. `repo?` marks a working tree,
  # entered like any other folder. `files` are this dir's own direct files, backups diverted out.
  # `hidden_count` is how many of its own files FILE_CAP left out (0 for a hand-built Dir).
  Dir = Data.define(:node_id, :name, :path, :repo?, :children, :files, :hidden_count) do
    def initialize(hidden_count: 0, **fields) = super(hidden_count:, **fields)

    # The files the cap left out anywhere in this subtree: what a panel adds to the files it drew to
    # count the folder, and the "Showing X of Y" it prints when this is not zero.
    def subtree_hidden_count = hidden_count + children.sum(&:subtree_hidden_count)

    # Whole-subtree answers, in memory over the tree already built. A repository renders closed
    # with a browser inside it, so its summary must count the whole repo, not its own files.
    # Backups are in neither answer, correctly: they are diverted to `#backups`, which the Files
    # panel renders wherever they sit.
    def subtree_file_ids = files.map(&:node_id) + children.flat_map(&:subtree_file_ids)
    # This dir and every dir beneath it — what #recent_files leaves out for a dir it is told to skip.
    def subtree_dir_ids = [ node_id ] + children.flat_map(&:subtree_dir_ids)
    def subtree_file_count = files.size + children.sum(&:subtree_file_count)
  end

  # A flattened view of `#tree`'s repo dirs: every repository this folder holds, however deep.
  Repo = Data.define(:node_id, :name, :path)

  # One row of a page's Files section before its files load: the project folder itself (its own
  # root files) and each of its subfolders. `dir_ids` is the folder and every dir the walk entered
  # beneath it; the root's is the root alone, since its subfolders are rows of their own.
  Group = Data.define(:node_id, :name, :path, :repo, :dir_ids)
  # One group's newest files, newest first, and how many files it holds in all.
  Newest = Data.define(:total, :nodes)

  attr_reader :folder_id, :path, :total

  # `file_cap:` is the page's render budget by default; a caller that must see the whole folder
  # (Release::Snapshot, whose record is permanent) passes its own, and `truncated?` answers against
  # whichever cap was given.
  def initialize(user, project, tree: nil, file_cap: FILE_CAP)
    @file_cap = file_cap
    @user = user
    @tree = tree || Library::Tree.new(user)
    @folder_id = project.folder_node_id.presence
    @folder_id = nil unless @folder_id && @tree.dir?(@folder_id)
    @path = @folder_id && @tree.path_for(@folder_id)
    @repo_root_ids = Set.new
    @backups = []
    @dir_cap_hit = false
    # parent node_id => the child dirs the walk entered, recorded by #collect_dirs: the tree
    # #allocate divides the budget over, each dir appearing once even if `nodes` holds a cycle.
    @walk_children = Hash.new { |h, k| h[k] = [] }
    dir_ids = @folder_id ? collect_dirs(@folder_id) : []
    # Kept for #recent_files, which asks the same subtree a second, differently ordered question.
    @dir_ids = dir_ids
    # The root itself: collect_dirs flags only children, so a project whose folder is the working
    # tree must be asked separately or it shows no repository card.
    @root_repo = @folder_id ? working_tree?(@folder_id) : false
    @dir_ids_set = dir_ids.to_set
    # Files per walked dir, one GROUP BY: the true counts every panel heading reads, and what
    # #allocate divides FILE_CAP by.
    @counts = dir_ids.empty? ? {} : files_in(dir_ids).group(:parent_node_id).count
    @total = @counts.values.sum
    # Rows load on first read, not here, so the page can declare the folders on screen (#shown!)
    # after building its layout, which needs this walk. nil splits the cap across the whole tree.
    @shown = nil
  end

  # The folders this render draws files for, declared before any row loads. A folder panel shows
  # one folder at a time, so only the shown folders' own files split FILE_CAP; every other folder
  # loads from a second FILE_CAP, because repository cards, README links, Backups and the
  # editor's cover picker still read those rows. The project's own folder is always shown. Refuses after a read, which would
  # change a listing someone already saw.
  def shown!(dir_ids)
    raise ArgumentError, "shown! after the rows loaded" if @rows_loaded

    @shown = dir_ids.to_set.intersection(@dir_ids_set)
    @shown << @folder_id if @folder_id
    self
  end

  def available? = !@folder_id.nil?

  # The newest files anywhere under the folder: one query over the same subtree as `files_in`,
  # ordered by `updated_at` with `node_id` as tiebreak. Not part of the capped, name-ordered
  # listing, because the newest files may sort past FILE_CAP. [] without a query when the folder
  # is unavailable.
  #
  # Two kinds of file stay out, both in the query so the limit counts only showable files:
  #   * `skip:` Dirs from `#tree` whose whole subtree draws no tile on the page.
  #   * Backups: LightBurn rewrites `<stem>_backup.lbrn2` on every save, so they would crowd the
  #     row. #backup_names_sql is that rule in SQL.
  def recent_files(limit = 8, skip: [])
    dirs = @dir_ids - skip.flat_map(&:subtree_dir_ids)
    return [] if dirs.empty?

    files_in(dirs).where.not(*backup_names_sql)
                  .order(updated_at: :desc, node_id: :asc).limit(limit).to_a
  end

  # Is the project's folder itself a working tree? False when the folder is not available.
  def root_repo? = @root_repo

  def truncated?
    load_rows!
    @truncated
  end

  # The walk ran out of DIR_CAP before it ran out of tree — the panel words that differently from
  # "more files than tiles", since `total` counts only the dirs that were walked.
  def dir_cap_hit? = @dir_cap_hit

  # The folder's direct subfolders, nested — Dir objects with their own `children`/`files`.
  def tree
    load_rows!
    @tree_dirs
  end

  # Files at the folder's own root — the sweep's inbox.
  def loose
    load_rows!
    @loose
  end

  # { node_id => sentence } for the loose `rows` the next filing pass will leave where they are —
  # Project::LooseFilingNotes, asked for this listing's user.
  def loose_filing_notes(rows) = Project::LooseFilingNotes.for(user: @user, listing: self, rows:)

  # The project folder's own files and how many the cap left out: the root has no Dir to carry a
  # `hidden_count`. Not `truncated?`, which also reads a cut in folders nobody opened. A backup at
  # the root counts here though #loose diverts it, because the Files panel draws it in Backups.
  def loose_total = @folder_id ? @counts.fetch(@folder_id, 0) : 0

  def loose_hidden_count
    load_rows!
    loose_total - @loaded.fetch(@folder_id, 0)
  end

  # The panel layout's vocabulary of folders: `[[node_id, repo?, shelf], …]` for the depth-one
  # subfolders only. A nested folder renders inside its parent's panel, so its key must never reach
  # the layout.
  #
  # `shelf` is the folder's Shelf::Catalog::Entry by name, or nil. Order: ungrouped folders first
  # by name, then each group's folders together by group position, so a group's panels are adjacent
  # by default. A maker's saved order still wins (Project::PanelLayout.stored_order). One memoised query.
  #
  # Built off the walk, not `tree`, because the layout is built from this and the rows must not
  # load before #shown!.
  def panel_folders
    depth_one.each_with_index
             .sort_by { |d, i| e = shelf_entries[d.name]; [ e&.group ? 1 : 0, e&.group_position || 0, e&.group.to_s, i ] }
             .map { |d, _i| [ d.node_id, @repo_root_ids.include?(d.node_id), shelf_entries[d.name] ] }
  end

  # node_id => name of each depth-one folder, off the walk like #panel_folders, for a caller that
  # names the panels before the rows load.
  def panel_folder_names = depth_one.to_h { |d| [ d.node_id, d.name ] }

  # The project folder's own subfolders, by name: `[[node_id, name], …]`. Off the walk, so it
  # loads no row.
  def subfolders = depth_one.map { |dir| [ dir.node_id, dir.name ] }

  # The folder's own root first, then its subfolders by name. Off the walk: no row loads.
  def file_groups
    return [] unless @folder_id

    @file_groups ||=
      [ Group.new(node_id: @folder_id, name: nil, path: @path, repo: @root_repo, dir_ids: [ @folder_id ]) ] +
      depth_one.map do |dir|
        Group.new(node_id: dir.node_id, name: dir.name, path: @tree.path_for(dir.node_id),
                  repo: @repo_root_ids.include?(dir.node_id), dir_ids: subtree_ids(dir.node_id))
      end
  end

  # { group node_id => Newest } for every group holding a file, in ONE query whatever the number of
  # folders or files: each group's newest files (`updated_at`, then node_id), ranked in the
  # database and cut at the group's share of the tile cap. Not part of the name-ordered listing
  # (`tree`, `all_rows`), whose cut would hide exactly the newest files of a large folder. Backups
  # are out: a page draws them in a place of their own (`#backups`) or not at all. `skip:` group
  # ids are left out before the cap is shared, so a hidden folder takes none of it.
  #
  # Each group with a file gets at least one tile, so its `total` (COUNT(*) OVER its partition,
  # backups excluded) is read off a returned row and is never a guess.
  def newest_by_group(skip: [])
    skipped = skip.map(&:to_s).to_set
    groups = file_groups.reject { |group| skipped.include?(group.node_id) }
    sizes = groups.map { |group| group.dir_ids.sum { |id| tile_counts.fetch(id, 0) } }
    caps = groups.zip(self.class.share(@file_cap, sizes), sizes)
                 .filter_map { |group, share, size| [ group, [ share, 1 ].max ] if size.positive? }
    return {} if caps.empty?

    table = Node.arel_table
    # Which group a file belongs to: the CASE every window partitions by and the outer cut reads.
    group_of = Arel::Nodes::Case.new
    caps.each { |group, _| group_of.when(table[:parent_node_id].in(group.dir_ids)).then(Arel::Nodes.build_quoted(group.node_id)) }
    newest = Arel::Nodes::Window.new.partition(group_of).order(table[:updated_at].desc, table[:node_id].asc)
    ranked = files_in(caps.flat_map { |group, _| group.dir_ids }).where.not(*backup_names_sql)
               .select(table[Arel.star], group_of.as("files_group"),
                       Arel::Nodes::NamedFunction.new("ROW_NUMBER", []).over(newest).as("rank_in_group"),
                       Arel.star.count.over(Arel::Nodes::Window.new.partition(group_of)).as("group_total"))
    limit = Arel::Nodes::Case.new(table[:files_group])
    caps.each { |group, cap| limit.when(Arel::Nodes.build_quoted(group.node_id)).then(Arel::Nodes.build_quoted(cap)) }
    limit.else(Arel::Nodes.build_quoted(0))
    Node.from(ranked, :nodes).where(table[:rank_in_group].lteq(limit)).to_a
        .group_by { |node| node[:files_group] }
        .transform_values do |nodes|
          ordered = nodes.sort_by { |node| node[:rank_in_group].to_i }
          Newest.new(total: ordered.first[:group_total].to_i, nodes: ordered)
        end
  end

  # A node's folder as a display path relative to this folder: "" at its root, "laser/tiles"
  # beneath. What a Row carries as `section`.
  def section_for(node)
    dir = path_for(node).to_s
    dir == @path ? "" : dir.delete_prefix("#{@path}/")
  end

  # The dirs from one walked dir down to another beneath it, both ends included; [from] when equal,
  # nil when `to_id` is not beneath `from_id` in the walk. Answers before the rows load; a panel's
  # `?at=` that this cannot place falls back to the panel's own folder rather than a 404. The walk
  # is a tree (its `seen` set), so the recursion terminates.
  def walk_path(from_id, to_id)
    return [ from_id ] if from_id == to_id

    @walk_children[from_id].each do |child|
      rest = walk_path(child.node_id, to_id)
      return [ from_id ] + rest if rest
    end
    nil
  end

  # One Dir of the loaded tree by node id, or nil (the folder itself has none: its files are #loose).
  def dir(node_id) = (@dirs_by_id ||= flatten_dirs(tree).index_by(&:node_id))[node_id]

  def shelf_entries = @shelf_entries ||= Shelf::Catalog.by_name(@user)

  # Every backup-flagged Row anywhere in the folder, pulled out of `tree`/`loose`. Each keeps its
  # own `section`, where it really sits, because Backups is a cross-cutting group.
  def backups
    load_rows!
    @backups
  end

  # Every Row this listing holds anywhere, in no particular order. The one place that knows the
  # full set, so a caller finding a folder row by node_id reads it here rather than reconstructing
  # one from a node looked up elsewhere.
  def all_rows = @all_rows ||= loose + backups + flatten_files(tree)

  # Every node_id this listing holds anywhere. ThumbnailMap/AddonOrigins need this for every tile
  # the panel can render, backups included.
  def node_ids = @node_ids ||= all_rows.map(&:node_id)
  def node_id_set = @node_id_set ||= node_ids.to_set

  # The listing's own Row for one node_id, or nil if this listing does not hold it (outside the
  # folder, past FILE_CAP, or inside a repository DIR_CAP never entered). O(1) after the first
  # call; built once from `all_rows`, never per lookup.
  def row_for(node_id) = (@rows_by_id ||= all_rows.index_by(&:node_id))[node_id]

  # Full library path => node_id for every row this listing holds, built once per listing so a
  # page with several README-bearing repository cards does not rebuild it per card. String
  # arithmetic on the catalog's paths, never the disk.
  def path_index
    @path_index ||= all_rows.index_by { |row| "#{path_for(row.node)}/#{row.node.name}" }.transform_values(&:node_id)
  end

  # The node's full library path, not scoped to this folder (unlike `Row#section`), for Linked
  # rows. No extra query: the tree indexes every live dir the user owns.
  def path_for(node) = @tree.path_for(node.parent_node_id)

  # Every repository this folder holds, flattened out of the tree. See the Repo class comment.
  def repos = @repos ||= flatten_dirs(tree).select(&:repo?).map { |d| Repo.new(node_id: d.node_id, name: d.name, path: d.path) }

  # Is this node anywhere inside the folder, listed or not? Answered from the tree's ancestor
  # chain, never from `node_ids`: a file past FILE_CAP or DIR_CAP is still in the folder, not
  # "linked from elsewhere". A broken chain answers false (the row then renders as linked).
  def contains?(node)
    return false unless @folder_id
    parent = node.parent_node_id
    return false if parent.nil?
    chain = @tree.ancestors_of(parent)
    chain.present? && chain.include?(@folder_id)
  end

  # Splits `budget` across buckets holding `counts` items, returning how many each gets, in the
  # same order: the smallest buckets are filled whole and what is left is divided evenly among the
  # rest, so one big bucket can never take a small one's share. The total handed out is
  # min(budget, counts.sum), exactly. Ties go to the later bucket, by position.
  def self.share(budget, counts)
    out = Array.new(counts.size, 0)
    left = budget
    order = counts.each_index.sort_by { |i| [ counts[i], i ] }
    order.each_with_index do |i, pos|
      out[i] = [ counts[i], left / (order.size - pos) ].min
      left -= out[i]
    end
    out
  end

  private

  # The one load, on the first read of the rows: nothing after it changes what was loaded.
  def load_rows!
    return if @rows_loaded

    @rows_loaded = true
    rows = load_rows(allocate(@dir_ids))
    # Truncated on either cap: a walk that hit DIR_CAP is as incomplete as an over-long file list.
    @truncated = rows.size < @total || @dir_cap_hit
    by_parent = rows.group_by(&:parent_node_id)
    @loaded = by_parent.transform_values(&:size)
    @loose = bucket(by_parent[@folder_id] || [], "")
    @tree_dirs = @folder_id ? build_dirs(@folder_id, by_parent, "") : []
  end

  # The walk's first level, by name: the depth-one folders, which are the page's folder panels.
  def depth_one = @folder_id ? @walk_children[@folder_id].sort_by { |d| d.name.to_s } : []

  # dir node_id => how many of its own files to load. With nothing declared (#shown! never called),
  # the folder starts with FILE_CAP and at each dir `.share` splits it between the dir's own files
  # and each child's subtree, so every level is fair. `dir_ids` is breadth-first, parents before
  # children, which lets one pass do it.
  #
  # Two pots once #shown! was called: the shown folders' own files split one FILE_CAP, and every
  # other dir shares a second by the tree-fair rule. A shown dir gets nothing from the second pot,
  # so no dir loads twice.
  def allocate(dir_ids)
    return {} if dir_ids.empty?
    return spread(dir_ids, { dir_ids.first => @file_cap }, @counts) if @shown.nil?

    shown = dir_ids.select { |id| @shown.include?(id) }
    own = shown.zip(self.class.share(@file_cap, shown.map { |id| @counts.fetch(id, 0) })).to_h
    rest = @counts.reject { |id, _| @shown.include?(id) }
    spread(dir_ids, { dir_ids.first => @file_cap }, rest).each { |id, n| own[id] = own.fetch(id, 0) + n }
    own
  end

  # Hands each dir in `grant` its budget and passes it down the walk: a dir's own files (`counts`)
  # and each child's subtree under the same counts share what the dir was given.
  def spread(dir_ids, grant, counts)
    subtree = dir_ids.reverse_each.with_object({}) do |id, sums|
      sums[id] = counts.fetch(id, 0) + @walk_children[id].sum { |c| sums.fetch(c.node_id, 0) }
    end
    dir_ids.each_with_object({}) do |id, own|
      kids = @walk_children[id].sort_by { |c| [ c.name.to_s, c.node_id ] }
      parts = self.class.share(grant.delete(id) || 0, [ counts.fetch(id, 0), *kids.map { |c| subtree.fetch(c.node_id, 0) } ])
      own[id] = parts.first
      kids.each_with_index { |c, i| grant[c.node_id] = grant.fetch(c.node_id, 0) + parts[i + 1] }
    end
  end

  # The rows #allocate chose: each dir's first `n` files by name. One query either way — a plain
  # one when every dir is loaded whole (the ordinary, under-the-cap page), else ranked within each
  # dir (ROW_NUMBER, which SQLite and Postgres both have) and cut per dir by a CASE over only the
  # dirs that are cut, so the statement grows with the dirs the cap reached, never with the files.
  def load_rows(own)
    wanted = own.select { |_, n| n.positive? }
    return [] if wanted.empty?

    scope = files_in(wanted.keys)
    cut = wanted.reject { |id, n| n >= @counts.fetch(id, 0) }
    return scope.to_a if cut.empty?

    ranked = scope.select("nodes.*, ROW_NUMBER() OVER (PARTITION BY nodes.parent_node_id " \
                          "ORDER BY nodes.name, nodes.node_id) AS rank_in_dir")
    table = Node.arel_table
    limit = Arel::Nodes::Case.new(table[:parent_node_id])
    cut.each { |id, n| limit.when(Arel::Nodes.build_quoted(id)).then(Arel::Nodes.build_quoted(n)) }
    limit.else(table[:rank_in_dir])
    Node.from(ranked, :nodes).where(table[:rank_in_dir].lteq(limit)).to_a
  end

  def files_in(dir_ids)
    @user.nodes.present.where(kind: "file", parent_node_id: dir_ids).visible_entries(false)
  end

  # FileAttachment.backup? as a WHERE fragment, composed from BACKUP_SUFFIX and BACKUP_EXTS, never
  # a copy of the strings. `_` is a LIKE wildcard, so the pattern is sanitized, and the ESCAPE
  # clause is what makes that work on SQLite, which has no default escape character.
  def backup_names_sql
    patterns = FileAttachment::BACKUP_EXTS.map do |ext|
      "%#{Node.sanitize_sql_like("#{FileAttachment::BACKUP_SUFFIX}.#{ext}")}"
    end
    [ patterns.map { "LOWER(name) LIKE ? ESCAPE '\\'" }.join(" OR "), *patterns ]
  end

  # Splits one dir's (or the root's) fetched file nodes into Rows and backups, diverting backups
  # into `@backups`. Sorted by name here rather than trusting the SQL order.
  def bucket(nodes, section)
    nodes.sort_by { |n| n.name.to_s }.each_with_object([]) do |node, out|
      row = Row.new(node:, attachment: nil, linked: false, section:)
      row.backup? ? @backups << row : out << row
    end
  end

  def build_dirs(parent_id, by_parent, parent_path)
    @tree.children_of(parent_id)
         .reject { |d| hidden_dir?(d.name) }
         .select { |d| @dir_ids_set.include?(d.node_id) } # only dirs the walk actually entered (DIR_CAP)
         .sort_by { |d| d.name.to_s }
         .map do |d|
      child_path = parent_path.empty? ? d.name : "#{parent_path}/#{d.name}"
      Dir.new(node_id: d.node_id, name: d.name, path: @tree.path_for(d.node_id),
              repo?: @repo_root_ids.include?(d.node_id),
              files: bucket(by_parent[d.node_id] || [], child_path),
              hidden_count: @counts.fetch(d.node_id, 0) - @loaded.fetch(d.node_id, 0),
              children: build_dirs(d.node_id, by_parent, child_path))
    end
  end

  def flatten_files(dirs)
    dirs.flat_map { |d| d.files + flatten_files(d.children) }
  end

  def flatten_dirs(dirs)
    dirs.flat_map { |d| [ d ] + flatten_dirs(d.children) }
  end

  # Files per walked dir with backups left out: what #newest_by_group shares the tile cap by. Not
  # `@counts`, which counts backups: a backup takes no tile in a row, so sharing by it would hand a
  # folder of backups slots it can never fill and cut another row short. One GROUP BY, on first use.
  def tile_counts
    @tile_counts ||= @dir_ids.empty? ? {} : files_in(@dir_ids).where.not(*backup_names_sql).group(:parent_node_id).count
  end

  # A walked dir and every dir the walk entered beneath it. The walk is a tree (#collect_dirs'
  # `seen` set), so the recursion terminates.
  def subtree_ids(dir_id) = [ dir_id ] + @walk_children[dir_id].flat_map { |child| subtree_ids(child.node_id) }

  # Breadth-first from the folder itself, which is always entered. The `seen` set guards against
  # cycles, which a row set can represent though a mount cannot.
  #
  # A working tree is flagged, not stopped at: its files and subfolders are walked like any other
  # (bounded by DIR_CAP); only its `.git` marker is skipped, by #hidden_dir?.
  def collect_dirs(root_id)
    out = [ root_id ]
    queue = [ root_id ]
    seen = Set[root_id]
    until queue.empty? || out.size >= DIR_CAP
      parent = queue.shift
      @tree.children_of(parent).each do |child|
        next unless seen.add?(child.node_id)
        next if hidden_dir?(child.name)
        @repo_root_ids << child.node_id if working_tree?(child.node_id)
        @walk_children[parent] << child
        out << child.node_id
        queue << child.node_id
      end
    end
    # A non-empty queue is the precise signal that the cap stopped the walk. Do not compare
    # `out.size` with DIR_CAP: a tree that lands on DIR_CAP exactly with nothing queued was walked
    # whole.
    @dir_cap_hit = !queue.empty?
    out
  end

  def working_tree?(dir_id)
    @tree.children_of(dir_id).any? { |d| Library::RepoMetadata.marker?(d.name) }
  end

  # The one dir-skipping rule for this walk, used by both collect_dirs and build_dirs. The names
  # live in Library::BuildOutput; this composes, never re-lists.
  def hidden_dir?(name)
    name.to_s.start_with?(".") || Library::BuildOutput.dir?(name)
  end
end
