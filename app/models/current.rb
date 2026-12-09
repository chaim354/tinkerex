# Request-scoped flags. CurrentAttributes resets every attribute around each request and each job,
# so nothing set here outlives the request that set it.
#
# `library_unreachable` is set where a FileLayer::FetchError is rescued into degraded output during
# a render (Readme, MarkdownFile, RepoCard, GerberSets, GerberArchive, ThreeMfManifest; CLAUDE.md
# §14d), and read only by the layout's banner.
#
# A setter that caches must rescue outside its `Rails.cache.fetch`: a rescue inside the block puts
# its nil into the cache, and the outage then reads as "no data" for the cache's lifetime.
#
# Each setter rescues FetchError in an arm of its own and leaves NotFound silent: a file that is
# gone is not an outage.
#
# The banner never probes the store: a page that did not touch the port says nothing. Asking the
# port from the layout would put the WAN in the metadata path on every page (CLAUDE.md §2).
class Current < ActiveSupport::CurrentAttributes
  attribute :library_unreachable

  # Setting.get's cache: per request and per job, never per process, because the in-Puma job
  # supervisor forks its workers and a process-wide memo misses writes from other processes.
  attribute :settings
end
