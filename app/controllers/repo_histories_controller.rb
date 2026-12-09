# What has happened in one repository, the repository-wide half of the file page's history panel.
# Session-authed, never the v1 API (§14d).
#
# One capped walk, `Git::History`, shared with the panel so they cannot drift. There must never be an
# uncapped "all history" call: a full walk over a network mount is far too slow.
#
# Read-only. Restore is not offered here: it is per-file, and belongs beside the file it changes.
class RepoHistoriesController < ApplicationController
  before_action :load_repo

  def show
    @result = Git::History.new(@local).for_repo
  end

  private

  # The same shape as LoadsLocalRepo#load_repo on purpose: two pages over one repository must agree
  # on whether it can be opened, and `LocalRepo#refusal` is the one answer. It refuses more than
  # reading history strictly needs (a lock file does not make `git log` wrong); a second, looser
  # refusal would be two answers to one question (§14a).
  def load_repo
    @root = current_user.nodes.present.find_by!(node_id: params[:root_id], kind: "dir")
    @local = Git::LocalRepo.open(current_user, @root)
    return if @local.committable?

    redirect_to files_path, alert: @local.refusal
  end
end
