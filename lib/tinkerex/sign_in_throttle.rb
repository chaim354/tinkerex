# frozen_string_literal: true

require "ipaddr"

module Tinkerex
  # The numbers both human-credential doors throttle by: the web sign-in (Users::SessionsController)
  # and the device login (V1::Devices::LoginsController#create). One definition, so the two doors
  # cannot drift; each passes them to Rails' own `rate_limit`.
  #
  # This replaces Devise :lockable, which was a weapon: it counted failures per account from every
  # source, so anyone who knew an address could lock its owner out. `config.lock_strategy` is
  # `:none`. Two windowed counters instead, neither of which touches the owner signing in elsewhere:
  #
  #   PER_SOURCE   one source, any accounts: bounds spraying a password across many addresses.
  #   PER_ACCOUNT  one source, one account: bounds guessing at a single account from one source
  #                (ten an hour), and blocks only that source.
  #
  # There is deliberately no limit per account across all sources: an attacker can fill any such
  # counter and lock the owner out. A distributed guesser is bounded instead by the 10-character
  # password floor and bcrypt cost 12 (config/initializers/devise.rb).
  #
  # Both counters gate the action, not just failures: a correct password on the eleventh attempt is
  # refused too, or the limit would tell a guesser which guess was right.
  module SignInThrottle
    PER_SOURCE  = { to: 10, within: 3.minutes }.freeze
    PER_ACCOUNT = { to: 10, within: 1.hour }.freeze

    # A source is an IPv4 address or an IPv6 /64: one host is routinely handed a whole /64, so per
    # address would give one machine 2^64 budgets. An IPv4-mapped address counts as its IPv4.
    # Anything unparsable is used verbatim, never dropped: it still needs a budget of its own.
    def self.source(ip)
      addr = IPAddr.new(ip.to_s)
      addr = addr.native if addr.ipv4_mapped?
      addr.ipv6? ? "#{addr.mask(64)}/64" : addr.to_s
    rescue IPAddr::Error
      ip.to_s
    end

    # The PER_ACCOUNT key. The address is normalised as User normalises it, so `Owner@x.com ` and
    # `owner@x.com` share one budget, and digested, so the cache table holds no email addresses. An
    # address with no account gets a budget like any other, so the limit cannot reveal which exist.
    def self.account_key(email, ip)
      "#{Digest::SHA256.hexdigest(email.to_s.strip.downcase)}:#{source(ip)}"
    end
  end
end
