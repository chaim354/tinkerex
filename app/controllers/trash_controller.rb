# Server-rendered web Trash view: list deleted files and restore them (Trash::RestoresController).
#
# THROUGH THE PORT, BECAUSE EVERY BACKEND HAS A TRASH — the decision this file records, since
# Phase 4 offered three answers and only one of them is honest here:
#
#   - 501 it. That is what V1::TrashController does, and it is right THERE: the v1 trash is the
#     chunk one (tombstones + kept versions), a share library's is a different mechanism, and no
#     API exists for the second. But this page is not that API. "This deployment has no trash"
#     would be false — a share/s3 library has `.trash/<node_id>/<name>` and FileLayer#undelete,
#     both built in 2b — and a 501 rendered as an HTML page to a human is a strange artifact of
#     an API decision leaking into a UI.
#   - Hide the nav link + gate the route. Same false claim, told by omission instead of status
#     code, and hiding a link while leaving the URL live is the half-truth this phase exists to
#     kill.
#   - Make it work. FilesController#destroy now puts share/s3 bytes in `.trash`; without this
#     page that is a delete with no undo, while `undelete` sits unused three files away.
#
# So `trashed` is a READ verb every adapter answers (chunk delegates to Sync::Trash, keeping one
# definition of the trash rather than two), and `restore` is one call to the port's `undelete` on
# every backend since Stage 2 (no more branch here than in #destroy). Deletes are versioned
# tombstones in chunk mode and moved bytes on share/s3 — what "restore" MEANS differs, which is
# why the port answers it and this controller does not.
class TrashController < ApplicationController
  include TrashOrigins

  # GET /trash — what this deployment can bring back, newest-deleted first.
  #
  # The Size column used to come from current_user.versions, which is EMPTY on share and s3 — the
  # same lie #index and #show told before Task 6, in a third spelling. TrashEntry is
  # backend-neutral by construction, which is the port's whole job.
  #
  # WHERE EACH ONE CAME FROM (UX audit D7, 2026-11-02): two deleted README.md files could not be told
  # apart. `@origins` is node_id => Origin, built in three queries however long the trash is
  # (#origins_for) — page_query_budget_test.rb's trash case grows the tombstones and asserts that.
  def index
    @entries = FileLayer.current.trashed(current_user)
    @origins = origins_for(@entries)
  end
end
