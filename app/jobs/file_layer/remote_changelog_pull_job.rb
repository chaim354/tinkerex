# frozen_string_literal: true

module FileLayer
  # The recurring per-user pull that keeps chunk_remote's local `nodes` mirror fresh. Scheduled
  # from config/recurring.yml, where the interval is stated.
  #
  # Without it, a node another device or the sync server created stays invisible to the maker UI
  # until this app makes a write of its own: only those writes call `ChunkRemote#refresh!`. This is
  # the one sanctioned freshness mechanism; a read path must never pull synchronously (§14a). The
  # trade is bounded staleness, the same one Library::ScanJob's poll makes for share/s3.
  class RemoteChangelogPullJob < ApplicationJob
    queue_as :background

    # The user can be deleted between .pull_all!'s fan-out and this running; nothing to pull.
    discard_on ActiveRecord::RecordNotFound

    # One pull per user at a time, so a slow or unreachable sync server cannot stack up pulls for
    # the same user. :discard because the next tick re-reads the changelog from wherever the cursor
    # sits, a better retry than a queued stale request. duration matches the recurring interval:
    # one tick of cover for a worker that dies mid-pull.
    limits_concurrency to: 1, key: ->(args) { args[:user_id] },
                       duration: 2.minutes, on_conflict: :discard

    # Deliberately ungated: this is a command, and a caller who names a user gets the pull on any
    # backend rather than a silent no-op that looks like "nothing changed".
    #
    # `transport:` is a test seam. In production the transport is built per user from
    # `user.sync_device_token`, never from one process-wide token: a shared token makes every
    # user's pull read the same remote library (§8, §14a).
    #
    # A user with no sync_device_token is skipped, not provisioned. Provisioning belongs to a
    # user's own first library write; this sweep reaches every user row and must not mint a remote
    # library for accounts that never open Files.
    #
    # No rescue: a failing pull (unreachable server, rejected token) propagates, Solid Queue records
    # one failed execution, and the next tick is the retry.
    def perform(user_id:, transport: nil)
      user = User.find(user_id)
      return if transport.nil? && user.sync_device_token.blank?

      ChunkRemote::ChangelogSync.new(user, transport: transport || default_transport(user)).call
    end

    # Only enqueues, one job per user, so one unreachable library cannot stop the sweep for anyone
    # else.
    #
    # The gate is here, not in #perform: this is the schedule, fired on every deployment.
    # It is a class check rather than a capability because no capability asks "is `nodes` a mirror
    # of a remote changelog"; `syncable` cannot tell that apart from an in-process engine (§14a).
    def self.pull_all!
      return unless FileLayer.current.is_a?(FileLayer::ChunkRemote)

      User.find_each { |user| perform_later(user_id: user.id) }
    end

    private

    # Built lazily so loading this class never demands CHUNK_REMOTE_URL. #perform has already
    # refused a blank token, so no second check here.
    def default_transport(user)
      ChunkRemote::Transport.new(base_url: ENV.fetch("CHUNK_REMOTE_URL"),
                                 token: user.sync_device_token)
    end
  end
end
