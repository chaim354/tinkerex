# frozen_string_literal: true

# Refuse to boot a deployment whose library backend is misconfigured, rather than surfacing it as a
# 500 on the first request: a misconfiguration that only shows up later is worse than one that
# stops the boot.
#
# The backends get different depths of check, deliberately:
#
#   share -> config presence and a real filesystem probe. The mount is local, the probe is
#            microseconds, and File.writable? lies under the ACLs this backend targets (#writable!).
#   s3    -> config presence only, never the network. Boot must not depend on a third party being
#            reachable, which trades a clear config error for a crash loop on someone else's
#            outage. Reachability and credentials surface on first use as FileLayer::FetchError,
#            which is retryable by design.
#
# Not caught, s3: a missing bucket, wrong or expired credentials, a wrong prefix, an unreachable
# endpoint. All are first-use FetchErrors by the decision above; the knobs being present is the
# whole of s3's boot claim.
#
# Not caught, share: an unmounted share. An unmounted mount point is a real, writable, empty
# directory, so no check here can tell it from a mounted one; FileLayer::Share#library_present?
# uses emptiness at read time instead, and an empty root is legitimate at boot (a new library).
#
# Also not caught: a leaked probe. The probe is unlinked in an `ensure`, but a SIGKILL between write
# and unlink leaves a dotfile that makes library_present? read an unmounted share as mounted. That
# is the same known hole as a stale .DS_Store and a deliberate trade: probing nothing would swap it
# for a silent read-only library that fails on the first upload. The probe is named with the
# Scanner's TEMP_PREFIX so a leak is never indexed.
module LibraryBackendCheck
  Error = Class.new(StandardError)

  # The backends a deployment may name, and the one list of them. FileLayer.build's `case` has one
  # arm per name and no other (factory_test.rb pins both directions). The retired embedded `chunk` is
  # absent on purpose: it is refused, not aliased (CLAUDE.md §14a). Each member is frozen by the
  # magic comment: `configured` hands out these very Strings, and a caller's `<<` must not rewrite them.
  NAMES = %w[share s3 chunk_remote].freeze

  # A LIBRARY_BACKEND that names no backend: a typo, a case or space variant, or a retired name. An
  # ArgumentError, deliberately not an Error: Library::RepoMetadataPurge rescues Error alone, to
  # decline where nothing is configured, and an unknown value is a misconfigured deployment that must
  # stay loud there.
  UnknownBackend = Class.new(ArgumentError)

  # Refused with the reason, so a retired name does not read as a typo. Not aliased: a deployment
  # still carrying `chunk` keeps its library on a sync server it was never pointed at, and serving
  # it some other backend would hand it an empty library that reads as data loss.
  RETIRED = {
    "chunk" => "the embedded sync engine, retired 2026-08-25 -- a library on a sync server is now " \
               "chunk_remote, which reaches it at CHUNK_REMOTE_URL"
  }.freeze

  # The one reading of LIBRARY_BACKEND, with three answers: nil when nothing is named (unset or
  # blank), the member of NAMES it names, or UnknownBackend. The boot (boot!) and the factory
  # (FileLayer.build) both consume it: the boot asks whether this deployment may start, the factory
  # which adapter to build, and on nil the factory builds the hermetic `share` while only
  # production's boot refuses. Neither derives the name itself, or a typo can pass the boot guard
  # and then 500 every response, /up included, from the CSP's connect_src lambda.
  # (Tinkerex::Registration still reads the raw string. When it moves to this answer, hand it the
  # name rather than call a raising reader from its own initializer: one typo, one refusal.)
  #
  # Reject, never normalise: " share" and "S3" are typos, and fixing them silently would run the
  # deployment on a guess nobody wrote down. Returns the member of NAMES itself, never the raw
  # string, so nothing downstream holds a value no check has seen.
  def self.configured(env: ENV)
    return nil if unset?(env)

    raw = env["LIBRARY_BACKEND"]
    name = NAMES.find { |known| known == raw }
    return name if name

    retired = " (#{RETIRED[raw]})" if RETIRED.key?(raw)
    raise UnknownBackend, "unknown LIBRARY_BACKEND #{raw.inspect}#{retired}: expected one of #{NAMES.join(' | ')}"
  end

  # Unset and blank are one state, defined once: an empty .env line names no backend any more than a
  # missing one does. `configured` and required_in_production! both ask this.
  def self.unset?(env) = env["LIBRARY_BACKEND"].to_s.strip.empty?
  private_class_method :unset?

  # The boot's question, and config/initializers/library_backend_check.rb's only call (pinned
  # statically by library_backend_required_test.rb, since the test env skips that file). Unknown
  # refuses every boot, the entrypoint's `bin/rails db:prepare` included. Named runs that backend's
  # check!. Nothing named depends on the environment: production refuses, development boots and the
  # factory builds share. Do not make development refuse it too: that breaks an unconfigured dev
  # box's `bin/setup` one step earlier rather than fixing anything (§14a).
  def self.boot!(env: ENV, production: Rails.env.production?)
    name = configured(env:)
    return check!(env:, backend: name) if name

    required_in_production!(env:, production:)
  end

  # The knobs an s3 library cannot be built without. Not LIBRARY_S3_REGION, which defaults to
  # "auto" (R2's value), and not LIBRARY_S3_ENDPOINT or LIBRARY_S3_PREFIX, which are genuinely
  # optional (a missing prefix means the whole bucket).
  S3_REQUIRED = %w[LIBRARY_S3_BUCKET LIBRARY_S3_ACCESS_KEY_ID LIBRARY_S3_SECRET_ACCESS_KEY].freeze

  # SYNC_ADMIN_TOKEN is required because a fresh chunk_remote deployment provisions every user's
  # library lazily through the sync server's admin door (FileLayer::ChunkRemote::Provisioning, §8);
  # unset, it boots cleanly and then fails each user's first write, which is the later-than-boot
  # failure this module exists to prevent. It must equal the sync server's own SYNC_ADMIN_TOKEN.
  #
  # CHUNK_REMOTE_TOKEN is not required: no request path reads it, since each user has their own
  # `users.sync_device_token`. Its remaining uses (config/ci.rb's readiness probe, bin/sync-server)
  # are local dev/CI helpers against an ephemeral sync server; do not restore it here on the
  # strength of finding it grepped elsewhere.
  #
  # SYNC_PUBLIC_URL is the sync server's address as devices reach it, and it is not
  # CHUNK_REMOTE_URL, which is where this process dials the same server. On one box they differ on
  # purpose: the app's address resolves only on its own container network, and devices come in
  # through a proxied host or published port. Neither derives from the other. Required because unset,
  # every desktop sign-in fails. Presence only: the devices' address need not even resolve from
  # inside the container, so no probe from here could judge it.
  CHUNK_REMOTE_REQUIRED = %w[CHUNK_REMOTE_URL SYNC_ADMIN_TOKEN SYNC_PUBLIC_URL].freeze

  # One backend's own configuration, for a name its caller already resolved: boot! passes what
  # `configured` read, and each of FileLayer.build's arms passes its own, so a bad configuration is
  # explained even when the boot guard did not run (the test env) or ENV changed after boot.
  #
  # `backend:` has no default on purpose: a private default can drift from the factory's, leaving
  # the backend reachable without LIBRARY_BACKEND as the one the guard never checks (§14a).
  #
  # One injection seam for configuration: `env`. A `path:` keyword beside it is a trap: `path: nil`
  # cannot mean both "unset" and "not passed", and one defaulting to env["LIBRARY_PATH"] would read
  # the share CI leg's ambient value and make the share tests stop testing.
  def self.check!(backend:, env: ENV)
    case backend
    when "share" then check_share!(env["LIBRARY_PATH"])
    when "s3"    then check_s3!(env)
    when "chunk_remote" then check_chunk_remote!(env)
    end
    # No `else`: both callers pass a name `configured` has already validated, and an unknown value
    # is refused there, once, with one message.
  end

  # Production refuses to boot with no backend named. Development boots on it and the factory builds
  # share (§14a); in production the gap would 500 every request, /up included, because the CSP
  # header's connect_src lambda resolves FileLayer.current per response. Exempt: the image build's
  # assets:precompile (SECRET_KEY_BASE_DUMMY), which boots production with nothing set. An unknown
  # value is not this method's to judge: boot! asks `configured` first.
  def self.required_in_production!(env: ENV, production: Rails.env.production?)
    return nil unless production
    return nil if env["SECRET_KEY_BASE_DUMMY"].present?
    return nil unless unset?(env)

    raise Error, "LIBRARY_BACKEND is not set (#{NAMES.join(' | ')}). A production deployment " \
                 "must name its library backend; without one every request, /up included, answers 500."
  end

  # Config presence only, and no network, for the reason the s3 guard gives: a boot that depends on a
  # third party being reachable turns a blip into a crash loop. A down sync server is exactly what
  # chunk_remote is built to survive (reads answer from the local mirror), so refusing to boot for
  # it would defeat the design.
  def self.check_chunk_remote!(env)
    missing = CHUNK_REMOTE_REQUIRED.reject { |knob| env[knob].present? }
    return if missing.empty?

    # The list comes first and ends at the dash; everything after explains all three knobs whichever
    # are missing, so a test asserts on the list (library_backend_check_test.rb).
    raise Error, "LIBRARY_BACKEND=chunk_remote requires #{missing.join(', ')} — " \
                 "CHUNK_REMOTE_URL is the sync server's address as THIS APP dials it, and " \
                 "SYNC_PUBLIC_URL is the same server's address as DEVICES reach it: a desktop app " \
                 "that signs in here is handed it in the login answer. They are different addresses " \
                 "on purpose -- on one box the app dials a name only its own container network " \
                 "resolves (http://sync:3000 under compose, http://tinkerex-sync:3000 under Kamal), " \
                 "while devices come in through the published port or a proxied host name -- so " \
                 "neither can stand in for the other. SYNC_ADMIN_TOKEN is the operator credential " \
                 "this deployment auto-provisions every new user's library with " \
                 "(FileLayer::ChunkRemote::Provisioning calls POST /v1/admin/libraries on that " \
                 "server with it); without it this deployment cannot provision a library for ANY " \
                 "user -- it must be the SAME value the sync server's own SYNC_ADMIN_TOKEN carries, " \
                 "or every provisioning attempt gets refused as an unrecognised credential (a " \
                 "mismatch is not caught here, only on a user's first write, as a FetchError)."
  end

  def self.check_s3!(env)
    # blank?, not key?: "" and "   " are the same operator error as unset, and calling them
    # configured hands the SDK a blank bucket to fail on later, naming none of our knobs.
    missing = S3_REQUIRED.reject { |knob| env[knob].present? }
    return if missing.empty?

    # All of them, in one message: one missing knob per restart makes the operator boot N times.
    raise Error, "LIBRARY_BACKEND=s3 requires #{missing.join(', ')} — set " \
                 "#{'it' if missing.one?}#{'them' unless missing.one?} to the bucket and " \
                 "credentials for the S3-compatible storage holding the library. Optional: " \
                 "LIBRARY_S3_REGION (default \"auto\"), LIBRARY_S3_ENDPOINT (set for " \
                 "R2/SeaweedFS/MinIO), LIBRARY_S3_PREFIX (the library's root in the bucket)."
  end

  def self.check_share!(path)
    raise Error, "LIBRARY_BACKEND=share requires LIBRARY_PATH (the mounted directory to index)" if path.blank?
    unless File.exist?(path)
      # The common case is a container with nothing mounted at /library (the image's default
      # LIBRARY_PATH). It must keep refusing: uploads into the container's own filesystem read as
      # data loss on the next recreate. The message says how the mount is made.
      raise Error, "LIBRARY_PATH #{path.inspect} does not exist — the library folder is not mounted " \
                   "there. With the compose file, LIBRARY_HOST_PATH in .env names the folder bound " \
                   "to /library (default: the compose file's own folder); with docker run, " \
                   "-v /path/to/your/files:/library. Outside a container, check the path is spelled " \
                   "correctly and that the mount point has been created"
    end
    raise Error, "LIBRARY_PATH #{path.inspect} is not a directory" unless File.directory?(path)
    raise Error, "LIBRARY_PATH #{path.inspect} is not readable" unless File.readable?(path)
    # Last, so a missing root says "does not exist", not "is not writable": the checks above answer
    # questions this one cannot even ask.
    writable!(path)
  end

  # A real write, not File.writable?, which tests POSIX mode bits and ignores NFSv4/SMB ACLs, a
  # read-only SMB export and a remount-ro, all live possibilities for this backend's mounted
  # directory. The operator would learn the truth from a failed upload instead of a refused boot.
  #
  # No unit test can tell the two implementations apart; only an ACL-bearing filesystem can, so
  # substituting File.writable? keeps the suite green. Do not simplify it back on the tests' evidence.
  #
  # Named with the Scanner's TEMP_PREFIX (skipped at every depth): a boot can land inside a scan, and
  # a probe the scan indexed would vanish on unlink as an observation that can never pair, whose
  # tombstone trips the mass-deletion guard and refuses every scan after it (§14b). The random
  # suffix keeps two boots from colliding.
  #
  # That reference is lib/ reaching into app/, and app constants are not autoloadable while
  # initializers run, so the initializer calls check! from after_initialize. Any new, earlier caller
  # must do the same or not call this method.
  def self.writable!(path)
    probe = File.join(path, "#{Library::Scanner::TEMP_PREFIX}probe-#{Process.pid}-#{SecureRandom.hex(4)}")
    begin
      File.binwrite(probe, "")
    rescue SystemCallError => e
      raise Error, "LIBRARY_PATH #{path.inspect} is not writable (#{e.class}: #{e.message}) — " \
                   "phase 2b writes uploads and moves deletes into .trash/, so a read-only " \
                   "share cannot back a library. Check the mount options and the export's " \
                   "permissions for the user this process runs as."
    ensure
      # Must not leak (see the header): Share#library_present? reads an empty root as unmounted, so a
      # stale probe would make an unmounted share look mounted and turn every retryable FetchError
      # into a terminal NotFound.
      begin
        File.unlink(probe)
      rescue SystemCallError
        nil
      end
    end
  end
end
