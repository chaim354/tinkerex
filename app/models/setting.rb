# Deployment-wide facts chosen in the app. Read through `get`, written through `put`, and nothing
# else touches the table.
#
# `get` is cached per request and per job (Current.settings), never per process: Solid Queue's
# Puma plugin forks its workers, and a value memoised in one process never hears of a `put` in
# another (CLAUDE.md §14a, the share root). One request or job sees one value throughout. Stored
# values are frozen, so no caller edits what the next one is handed.
#
# No table means no value, and is not cached: older migrations build FileLayer.current, which reads
# a setting, so a database part-way through `db:migrate` must answer nil rather than raise.
class Setting < ApplicationRecord
  validates :key, presence: true, uniqueness: true

  class << self
    def get(key)
      cache = (Current.settings ||= {})
      return cache[key] if cache.key?(key)
      return nil unless table_exists?

      cache[key] = find_by(key:)&.value&.freeze
    end

    # An upsert on the unique key, so two people confirming at once cannot raise RecordNotUnique. The
    # timestamps are Ruby's, not upsert's own CURRENT_TIMESTAMP: `changed_at` is compared with a
    # job's `enqueued_at`, which is Ruby's clock, and the two must be one clock (and one `travel_to`).
    def put(key, value)
      now = Time.current
      upsert({ key:, value: value.to_s, created_at: now, updated_at: now },
             unique_by: :key, update_only: %i[value updated_at], record_timestamps: false)
      Current.settings&.delete(key)
      value
    end

    def forget(key)
      where(key:).delete_all
      Current.settings&.delete(key)
    end

    # When the value last changed, for a job that must know whether it was queued before that.
    # Uncached: its one caller is a background scan, never a page.
    def changed_at(key) = where(key:).pick(:updated_at)

    def reset_cache! = Current.settings = nil
  end
end
