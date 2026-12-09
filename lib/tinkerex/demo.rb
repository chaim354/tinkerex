module Tinkerex
  # The public demo: one shared account a visitor signs into with one click, reset every night.
  #
  # One setting, and nothing of the demo exists without it. `DEMO_ACCOUNT_EMAIL` names the shared
  # account; blank means no button, no banner, no cap, and `POST /demo` answering 404. This module
  # is the one place that reads it, so a door asks `demo?` and never compares an address itself.
  #
  # Read on every call, never memoized: a test flips ENV between requests.
  #
  # By address, not by id: the nightly reset recreates the row, so a remembered id would name
  # yesterday's account. Both sides are normalized as Devise stores the column (case-insensitive,
  # stripped), or `Demo@Example.com` in a deploy file would name no account.
  #
  # What the demo may not do is decided at each door (account changes, reset mail, publishing, the
  # upload cap, device enrolment). This module says who the demo is and how large one file may be.
  module Demo
    Error = Class.new(StandardError)

    # Per file, on every upload door. docs/INSTALL.md documents the same 26214400.
    DEFAULT_MAX_UPLOAD_BYTES = 25 * 1024 * 1024

    # The configured address, downcased and stripped, or nil when demo mode is off.
    def self.email = normalize(ENV["DEMO_ACCOUNT_EMAIL"])

    def self.enabled? = !email.nil?

    # The User, or nil: demo mode off, or on before `bin/rails tinkerex:demo:setup` has created the
    # account (or mid-reset). Off, it asks the database nothing.
    def self.account
      address = email
      address && User.find_by(email: address)
    end

    # Whether the door may open: demo mode on, the account present, and no other account sharing its
    # library. On share and s3 every account indexes the one library (§8), so a visitor in the demo
    # would be handed another account's files. The nightly reset refuses the same condition
    # (DemoReset.refusal). The button, the links and POST /demo all ask this and nothing else.
    def self.available?
       account = self.account
       !account.nil? && Tinkerex::DemoReset.accounts_sharing_library(except: account).zero?
    end

    def self.demo?(user) = !user.nil? && demo_email?(user.email)

    # For the doors that hold an address before they hold a user (a reset request).
    def self.demo_email?(address)
      configured = email
      !configured.nil? && normalize(address) == configured
    end

    # DEMO_MAX_UPLOAD_BYTES, or the 25 MB default. A whole number of bytes or nothing: `25MB` would
    # read as 25 bytes through `to_i`, so anything but digits raises, at boot via validate!.
    def self.max_upload_bytes
      raw = ENV["DEMO_MAX_UPLOAD_BYTES"].to_s.strip
      return DEFAULT_MAX_UPLOAD_BYTES if raw.empty?
      return raw.to_i if raw.match?(/\A[1-9]\d*\z/)

      raise Error, "DEMO_MAX_UPLOAD_BYTES=#{raw.inspect} is not a whole number of bytes. Set it to " \
                   "one (26214400 is 25 MB), or leave it unset for that default."
    end

    # The sentence an upload door answers with, or nil when the file may go on: any account but the
    # demo, or a file within the cap. One wording for every door, naming the file and the limit.
    def self.upload_refusal(user, name:, size:)
      return nil unless demo?(user)

      limit = max_upload_bytes
      return nil if size.to_i <= limit

      "#{name} is larger than #{ActiveSupport::NumberHelper.number_to_human_size(limit)}, " \
        "the most the shared demo takes in one file."
    end

    # Called at boot (config/initializers/demo.rb). Nil when the configuration is acceptable. Only
    # while demo mode is on: off, nothing reads the cap, so a stale value is no one's problem.
    def self.validate!
      max_upload_bytes if enabled?
      nil
    end

    def self.normalize(address) = address.to_s.strip.downcase.presence
    private_class_method :normalize
  end
end
