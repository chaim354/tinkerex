# The repository a commit-box request is about, opened once and refused once: shared by
# RepoCommitsController (#show, #create) and RepoHeadBlobsController (#show), so the two can never
# disagree about whether a repository can be opened.
module LoadsLocalRepo
  extend ActiveSupport::Concern

  included do
    before_action :load_repo
  end

  private

  def load_repo
    @root = current_user.nodes.present.find_by!(node_id: params[:root_id], kind: "dir")
    @local = Maker::Git::LocalRepo.open(current_user, @root)
    return if @local.committable?

    redirect_to files_path, alert: @local.refusal
  end
end
