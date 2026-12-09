module Tinkerex
  # The public demo's nightly reset: whatever visitors did to the shared account is destroyed and
  # the committed seed (db/seeds/demo) is written back. The user is injected, so nothing here reads
  # DEMO_ACCOUNT_EMAIL.
  #
  # The phases, each logged in one line carrying "DemoReset" (what the morning-after check greps for):
  #
  #   1. Delete every live top-level node through the port. A directory delete cascades (§14a), so
  #      catalog and store stay agreed; the tombstones are trash tombstones no scan can revive.
  #   2. Recreate the account: destroy the row (the User model's `dependent:` chain is the tenant
  #      cleanup) and create a fresh one with the same address. A new id also signs out every visitor
  #      holding the old one. One transaction, so a failed create leaves the old row, not no account.
  #   3. Write the seed through `mkdir` + `write`, parents first, so every node is born with the
  #      path and content facts the scan will agree with.
  #   4. Scan inline, which discovers the seed's projects and sweeps them, then queue thumbnails: a
  #      port write is not an upload, and the scan sees these files as unchanged, so nothing else would.
  #   5. Purge the trash the deletes filled, with an explicit cutoff, never the env-driven job, whose
  #      LIBRARY_TRASH_DAYS=0 means keep forever and whose smallest window is a day.
  #
  # The purge is last on purpose: a purge that fails (an S3 listing cut short) then fails a reset
  # that has already put the demo back, not one that emptied the library and stopped.
  #
  # Nothing is touched until `.refusal` has answered nil.
  class DemoReset
    Refused = Class.new(StandardError)

    HANDLE = "demo".freeze
    DEFAULT_SEED_DIR = Rails.root.join("db/seeds/demo").freeze

    # The purge's cutoff is now plus this, not now. The reaper keeps anything not older than the
    # cutoff, and these entries were stamped by the store's clock, not ours; a store a second ahead
    # would keep exactly what the reset must clear. Nothing in the trash should survive a reset.
    PURGE_CLOCK_SLACK = 1.hour

    # The one definition of what the demo account is. tinkerex:demo:setup mints it once; every reset
    # mints it again.
    def self.create_account!(email)
      User.create!(email:, handle: HANDLE, password: SecureRandom.base58(32), confirmed_at: Time.current)
    end

    # nil, or the sentence a refusal carries: every reason a reset must not start, asked before it
    # touches anything and without the demo account, so setup can ask before minting one. Cheapest first:
    #
    #   - the seed directory is missing, or holds no file;
    #   - the port is neither share nor s3. chunk_remote has no byte write and no trash of this app's,
    #     so the reset would delete the library and fail to put anything back;
    #   - the library is shared. On share and s3 every account indexes one library (the reason
    #     REGISTRATION=open is refused there), so phases 1 and 5 would delete every other account's
    #     files. A reset runs only while the demo is the only account. `except:` is that account;
    #     nil (setup, before minting) counts every account.
    def self.refusal(seed_dir: DEFAULT_SEED_DIR, except: nil, port: FileLayer.current)
      seed_dir = Pathname.new(seed_dir)
      return "the demo seed directory #{seed_dir} does not exist; nothing was changed" unless seed_dir.directory?
      if seed_entries(seed_dir).none? { |_rel, path| path.file? }
        return "the demo seed directory #{seed_dir} holds no files to seed the library with; nothing " \
               "was changed"
      end
      unless port.is_a?(FileLayer::Share) || port.is_a?(FileLayer::S3)
        return "the demo reset rebuilds the library through the port's byte write and empties its " \
               "trash, which only a share or s3 library has; #{port.class} has neither, so nothing " \
               "was changed"
      end

      others = accounts_sharing_library(except:, port:)
      return nil if others.zero?

      "the demo would wipe a library #{others} other #{others == 1 ? 'account shares' : 'accounts share'}: " \
        "on share and s3 every account indexes the one library, so the reset's delete would take " \
        "their files too. Remove the other accounts, or give the demo a deployment of its own; " \
        "nothing was changed"
    end

    # How many accounts besides `except` index the same library: 0 behind a sync server, where each
    # account has its own library; every other account on share and s3.
    def self.accounts_sharing_library(except: nil, port: FileLayer.current)
      return 0 if port.capabilities.syncable?

      User.where.not(id: except&.id).count
    end

    # [relative path, Pathname] for every folder and file in the seed, parents first, in name order.
    # OS clutter is skipped as the scan skips it: the port refuses those names, and a Finder visit to
    # db/seeds/demo must not break the reset.
    def self.seed_entries(dir, prefix = nil)
      dir.children.sort.flat_map do |child|
        name = child.basename.to_s
        next [] if Library::OsClutter.clutter_segment?(name)

        rel = prefix ? "#{prefix}/#{name}" : name
        if child.directory? then [ [ rel, child ] ] + seed_entries(child, rel)
        elsif child.file? then [ [ rel, child ] ]
        else []
        end
      end
    end

    def initialize(user:, seed_dir: DEFAULT_SEED_DIR)
      @user = user
      @seed_dir = Pathname.new(seed_dir)
    end

    # Returns the new user; the injected one no longer exists.
    def call
      @port = FileLayer.current
      why = self.class.refusal(seed_dir: @seed_dir, except: @user, port: @port)
      raise Refused, why if why

      entries = self.class.seed_entries(@seed_dir)
      delete_library!
      user = recreate_account!
      write_seed!(user, entries)
      scan!(user)
      purge_trash!
      user
    end

    private

    def log(message) = Rails.logger.info("Tinkerex::DemoReset: #{message}")

    def delete_library!
      top = @user.nodes.present.where(parent_node_id: nil).order(:name).pluck(:node_id)
      top.each { |node_id| @port.delete(@user, node_id:) }
      log "deleted #{top.size} top-level entries from #{@user.email}'s library (user #{@user.id})"
    end

    def recreate_account!
      email = @user.email
      old_id = @user.id
      fresh = User.transaction do
        @user.destroy!
        self.class.create_account!(email)
      end
      log "recreated #{email} as user #{fresh.id} (was #{old_id})"
      fresh
    end

    def write_seed!(user, entries)
      folders = { "." => nil }
      entries.each do |rel, path|
        parent_node_id = folders.fetch(File.dirname(rel))
        name = File.basename(rel)
        if path.directory?
          folders[rel] = @port.mkdir(user, parent_node_id:, name:).node_id
        else
          path.open("rb") { |io| @port.write(user, parent_node_id:, name:, io:) }
        end
      end
      log "wrote #{entries.count { |_rel, path| path.file? }} files and #{folders.size - 1} folders " \
          "from #{@seed_dir}"
    end

    def scan!(user)
      Library::ScanJob.perform_now(user_id: user.id)
      queued = Previews::MissingBackfill.call(user:)
      log "scanned user #{user.id}'s library: projects #{user.projects.pluck(:name).inspect}, " \
          "#{queued} thumbnails queued"
    end

    # Library::TrashPurgeJob's two reapers, reached directly with this reset's cutoff. Its `#perform`
    # cannot be the door: it takes whole days and reads 0 as "keep forever". The reapers are private,
    # hence `send`; `.refusal` has already confined the port to the two adapters they serve.
    def purge_trash!
      job = Library::TrashPurgeJob.new
      cutoff = Time.current + PURGE_CLOCK_SLACK
      purged =
        if @port.is_a?(FileLayer::S3)
          job.send(:purge_s3!, @port, cutoff)
        else
          job.send(:purge_share!, @port.root, cutoff)
        end
      log "purged #{purged.to_i} trash entries"
    end
  end
end
