class Device < ApplicationRecord
  belongs_to :user

  validates :name, presence: true
  validates :token_digest, presence: true, uniqueness: true

  # Three things end a token:
  #   - Revocation deletes the row (Settings → Devices, or Settings → Users for an admin), so there
  #     is no `revoked_at` to filter on and nothing to reap.
  #   - A password change revokes every device (User#revoke_devices_after_password_change).
  #   - Idle expiry: a token unused for `DEVICE_IDLE_DAYS` stops authenticating. The row stays so
  #     the Devices page can say what happened.
  #
  # The clock is `last_seen_at`, stamped by V1::Authentication on every authenticated request, so
  # the rule needs no slack. A device never used counts from `created_at`.
  #
  # Idle expiry cannot touch file sync: on chunk_remote the desktop app syncs with the sync
  # server's own token and calls this app only for maker views, so a sync-only device idles out
  # here while its sync carries on (CLAUDE.md §14j).
  IDLE_DAYS_DEFAULT = 90

  # `0` keeps every token forever, as LIBRARY_TRASH_DAYS does: `0.days.ago` is now, so the obvious
  # reading would expire every device at once. Read per call. A value that is not a whole number of
  # days falls back to the default, never to "forever", which would turn expiry off silently.
  def self.idle_limit
    days = Integer(ENV.fetch("DEVICE_IDLE_DAYS", IDLE_DAYS_DEFAULT.to_s), exception: false)
    days = IDLE_DAYS_DEFAULT if days.nil? || days.negative?
    days.zero? ? nil : days.days
  end

  # The plaintext token is returned exactly once, at registration; only its digest
  # is stored.
  attr_reader :plaintext_token

  # `sync_device_id` is the sync server's id for this device's sibling (SyncGrant's `device_id`),
  # NULL wherever no grant was brokered. Recorded so revoking here can reach the sync server once
  # it has a door for it; written and not yet read.
  def self.register!(user:, name: "device", sync_device_id: nil)
    token = SecureRandom.urlsafe_base64(32)
    device = create!(user:, name:, token_digest: digest(token), sync_device_id:)
    device.instance_variable_set(:@plaintext_token, token)
    device
  end

  # nil for an unknown token and for an expired one. The caller stamps only what this returns, so a
  # refused request cannot restart the clock it was refused by.
  def self.authenticate(token)
    return nil if token.blank?

    device = find_by(token_digest: digest(token))
    device unless device&.expired?
  end

  def self.digest(token)
    Digest::SHA256.hexdigest(token)
  end

  def last_active_at = last_seen_at || created_at

  def expired?(limit = self.class.idle_limit)
    limit.present? && last_active_at < limit.ago
  end

  def touch_seen!
    update_column(:last_seen_at, Time.current)
  end
end
