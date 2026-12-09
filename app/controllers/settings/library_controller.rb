# Which folder is the library (share only). One page, two states told apart by
# Tinkerex::LibraryRoot.pending?: the first-run confirmation, then the change form. On s3 and
# chunk_remote it explains where files come from, with nothing to choose.
#
# Only an admin chooses the folder: on share every account indexes the one library, so a change
# rescans every account and Start over forgets every account's files. Other accounts see it
# read-only. The gate is User#can_manage_accounts?, which the demo never passes (and it is refused
# first by name anyway). Settings::LibraryChildren is gated the same way: it lists the mount,
# including folders outside the library.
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

    # PATCH /settings/library {relative, start_over: "1"?}. Only the Start over button sends
    # `start_over`, so any other submit keeps the catalog. LibraryRoot.choose! validates, probes and
    # writes the choice before anything is enqueued, so a refused folder changes nothing.
    def update
      first_run = Tinkerex::LibraryRoot.pending?
      # "Start over" only means something with a catalog to forget; on an empty one it is a switch.
      start_over = params[:start_over].present? && !Tinkerex::LibraryRoot.catalog_empty?
      rel = Tinkerex::LibraryRoot.choose!(params[:relative])

      if first_run
        # On share the first scan follows this confirmation, not the sign-up, through the same door.
        # Nothing can be scanning yet: pending pauses every schedule.
        Library::ScanJob.enqueue_first_for(current_user)
        redirect_to root_path, notice: "Your library is #{display(rel)}. Scanning it now."
      else
        # One job per user, each behind that user's running scan: every account's catalog follows
        # the folder.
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
      # The adapter's root, the one actually in use, never a second join of mount and choice.
      @root_missing = !@pending && !FileLayer.current.root.directory?
      @refusal = current_user.library_scan_refusal
      @refusal_counts = refusal_counts(@refusal)
    end

    # The numbers in a mass-deletion refusal, so the page can say them in a maker's words:
    # {doomed:, total:, limit:}, or nil for any other refusal. Parsed from the message written by
    # Library::Reconciler#guard_mass_deletion!, the only thing the column holds;
    # settings_library_refusal_test.rb uses the Reconciler's own raise, so a wording change fails it.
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
