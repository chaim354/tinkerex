# The web Trash: list deleted files; restoring is Trash::RestoresController.
#
# Through the port, because every backend has a trash: `trashed` is a read every adapter answers,
# and restore is the port's `undelete`. What a delete and a restore mean differs per backend (the
# sync server's tombstones, moved bytes in `.trash` on share/s3), which is why the port answers and
# this controller does not branch. Do not 501 or hide this page: on share/s3 it is the only undo.
class TrashController < ApplicationController
  include TrashOrigins

  # GET /trash: newest-deleted first. TrashEntry carries size from the port on every backend.
  # `@origins` says where each entry came from, in a constant number of queries
  # (page_query_budget_test.rb).
  def index
    @entries = FileLayer.current.trashed(current_user)
    @origins = origins_for(@entries)
  end
end
