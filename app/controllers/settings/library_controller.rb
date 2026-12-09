# WHICH FOLDER IS THE LIBRARY (K, 2026-10-20). One page, two states told apart by
# Tinkerex::LibraryRoot.pending?: the first-run confirmation, and once chosen, the change form. On s3
# and chunk_remote it renders the "where files come from" partial with nothing to choose, so the
# Settings link never leads to a dead end. Session-authed like every Settings page.
#
# ONLY AN ADMIN CHOOSES THE FOLDER (2026-10-21, the owner's call once Settings → Users gave the server
# an admin). On share every account indexes the one library, so a change rescans every account's
# catalog and Start over forgets every account's files: the change is to the SERVER, not to the
# account making it. Every other account sees the folder and its state, read-only. The gate asks
# User#can_manage_accounts?, the Users page's own answer, so the shared demo never passes it whatever
# its row says -- and is still refused first, by name. First run is no exception: every door that
# makes the first account makes it the admin (sign-up, tinkerex:owner), and a plain account that
# meets a pending library waits on the read-only page until an admin confirms it. LibraryChildren is gated
# like `update`: it lists the MOUNT, folders outside the library, and only the change form calls it.
module Settings
  class LibraryController < ApplicationController
    include Settings::LibraryGates

    # The page the redirect points at must not redirect to itself.
    skip_before_action :require_library_folder!
    before_action :require_share!, only: :update
    before_action :refuse_demo_account!, only: :update
    before_action :require_admin!, only: :update

    def show
      load_page
    end

    # PATCH /settings/library {relative, start_over: "1"?}. Only the Start over button carries
    # `start_over`, so a plain submit -- Switch, Use this folder, or Enter in the form -- keeps the
    # catalog. The choice is validated, probed and written by Tinkerex::LibraryRoot.choose! before
    # anything is enqueued, so a refused folder changes nothing.
    def update
      first_run = Tinkerex::LibraryRoot.pending?
      # "Start over" only means something with a catalog to forget; on an empty one it is a switch.
      start_over = params[:start_over].present? && !Tinkerex::LibraryRoot.catalog_empty?
      rel = Tinkerex::LibraryRoot.choose!(params[:relative])

      if first_run
        # THE FIRST SCAN FOLLOWS THE CONFIRMATION, NOT THE SIGN-UP (K §3), through the sign-up
        # form's own door. Nothing can be scanning yet: pending paused every schedule.
        Library::ScanJob.enqueue_first_for(current_user)
        redirect_to root_path, notice: "Your library is #{display(rel)}. Scanning it now."
      else
        # ONE CHANGE PER USER, EACH BEHIND THAT USER'S RUNNING SCAN (Library::RootChangeJob): on share
        # every account indexes the one library, so every catalog follows the folder.
        User.find_each { |user| Library::RootChangeJob.perform_later(user_id: user.id, start_over:) }
        verb = start_over ? "Starting over with" : "Switching to"
        redirect_to settings_library_path(scanning: 1), notice: "#{verb} #{display(rel)}."
      end
    rescue Tinkerex::LibraryRoot::Invalid => e
      @error = e.message
      load_page
      render :show, status: :unprocessable_entity
    end

    private

    def load_page
      @share = Tinkerex::LibraryRoot.share?
      return unless @share

      @can_change = current_user.can_manage_accounts?

      @pending = Tinkerex::LibraryRoot.pending?
      @relative = Tinkerex::LibraryRoot.relative.to_s
      @catalog_empty = Tinkerex::LibraryRoot.catalog_empty?
      @file_count = current_user.nodes.present.where(kind: "file").count
      # The ADAPTER's root, the one actually in use, rather than a second join of the two halves.
      @root_missing = !@pending && !FileLayer.current.root.directory?
      @refusal = current_user.library_scan_refusal
      @refusal_counts = refusal_counts(@refusal)
    end

    # THE NUMBERS IN A MASS-DELETION REFUSAL, so the page can say them in a maker's words (UX audit
    # F8) without printing the scan's own message, which is written for the failed-jobs row
    # ("scan would tombstone 9/10 observable files (90.0% > 20%)...", Library::Reconciler
    # #guard_mass_deletion!). {doomed:, total:, limit:} or nil -- any other refusal (a missing root)
    # has no numbers and the page says it generically. Read from the message because the column holds
    # nothing else; settings_library_refusal_test.rb builds its fixture with the Reconciler's own
    # raise, so a change to that wording reddens it rather than quietly falling to the generic arm.
    REFUSAL_COUNTS = %r{would tombstone (\d+)/(\d+)\b.*?> (\d+(?:\.\d+)?)%}
    def refusal_counts(message)
      m = REFUSAL_COUNTS.match(message.to_s) or return nil
      { doomed: m[1].to_i, total: m[2].to_i, limit: m[3] }
    end

    def display(rel) = rel.empty? ? "the whole mounted folder" : rel

    def refuse_demo_account!
      return unless Tinkerex::Demo.demo?(current_user)

      redirect_to settings_library_path, alert: "The shared demo account can't change the library folder.",
                                         status: :see_other
    end
  end
end
