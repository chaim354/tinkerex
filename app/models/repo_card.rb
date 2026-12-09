# One repository's card on the project page: the README rendered, the latest commit, the current
# tag, and links to the commit and history pages. Built fresh per render from Git::LocalRepo and
# the port, the same sources the dedicated repo pages read; never a new way to derive those facts.
#
# A card must never take the whole project page down. A corrupt `.git`, an unmounted share, a
# missing README or a repo dir with no `storage_path` degrades to a line in its own card, never a
# 500. `git_facts` and `Readme` both fail closed.
#
# Asks `capabilities.local_worktree?`, never `is_a?(FileLayer::Share)`
# (docs/invariants/git-editing.md).
#
# Subclassed rather than `Data.define(...) do ... end` so constants land on the class
# (`RepoCard::README_CAP`), not lexically on the enclosing scope.
class RepoCard < Data.define(:dir, :head, :tags, :readme_html, :readme_note, :refusal)
  # Aliases of Readme's constants, the same objects rather than second definitions that could
  # drift.
  README_NAMES = Readme::NAMES
  README_CAP = Readme::CAP
  README_READ_LIMIT = Readme::READ_LIMIT

  # `root_node` (the repo dir's own Node row) is fetched once for every repo on the page by the
  # controller, never here, so the repo count stays out of page_query_budget_test.rb.
  #
  # `link:` is where a resolved relative href in the README points. The public project page passes
  # its own; the default is the private page. A default because a card whose links silently
  # pointed nowhere would look exactly like a card with no links.
  DEFAULT_LINK = ->(id) { Rails.application.routes.url_helpers.file_path(id) }

  # `readme: false` builds the root card without one: the project's README is its own panel.
  # Nested repositories keep theirs, since a nested repo's README is not the project's.
  def self.for(user:, dir:, root_node:, listing:, capabilities:, link: DEFAULT_LINK, readme: true)
    head, tags, refusal = git_facts(user:, dir:, root_node:, capabilities:)
    # `dir.path` is the full library path, the shape `listing.path_index` keys on.
    card_readme = readme ? Readme.for(user:, rows: dir.files, base_path: dir.path, listing:, link:) : nil
    new(dir:, head:, tags:, readme_html: card_readme&.html, readme_note: card_readme&.note, refusal:)
  end

  class << self
    private

    # HEAD and the tags on it, local worktree only. A `root_node` with a blank `storage_path`
    # raises FileLayer::NotFound out of `LocalRepo#refusal` before any git call, so NotFound is
    # rescued here. `Rugged::OSError` does not descend from `Rugged::Error`, so both are named; a
    # real repository can go bad between the refusal check and the read, on a network filesystem
    # especially.
    def git_facts(user:, dir:, root_node:, capabilities:)
      return [ nil, [], "History is available where the library is a local folder." ] unless capabilities.local_worktree?
      return [ nil, [], "This repository's folder could not be found." ] if root_node.nil?

      local = Git::LocalRepo.open(user, root_node)
      return [ nil, [], local.refusal ] unless local.refusal.nil?

      [ local.head_summary, local.tags_at_head, nil ]
    # An unreachable store sets the layout's outage banner; a missing folder or a git error does
    # not. Same sentence from both.
    rescue FileLayer::FetchError => e
      Current.library_unreachable = true
      [ nil, [], "History unavailable (#{e.class.name.demodulize})." ]
    rescue Rugged::Error, Rugged::OSError, FileLayer::NotFound => e
      [ nil, [], "History unavailable (#{e.class.name.demodulize})." ]
    end
  end
end
