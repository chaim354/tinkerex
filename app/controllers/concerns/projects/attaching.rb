module Projects
  # WHAT THE TWO ATTACH DOORS SHARE: Projects::AttachmentsController (#new, #create) and
  # Projects::AttachmentRelocationsController#create. The project by `:project_id`, the ONE policy
  # object both call (Maker::AttachToProject — that class's header says why there is one), and the
  # node id read off the request the same way at each.
  module Attaching
    private

    def set_project
      @project = current_user.maker_projects.find_by!(slug: params[:project_id])
    end

    def attach_to_project
      Maker::AttachToProject.new(user: current_user, project: @project)
    end

    # `node_id` MUST BE A BARE STRING. It arrives from the request, so `node_id[a]=b` makes it an
    # ActionController::Parameters and `find_by(node_id: <Parameters>)` raises an uncaught
    # `TypeError: can't cast` — a 500 on a garbage param. `node_id[]=x` is subtler: it becomes an
    # unordered `IN (…) LIMIT 1`, which is the same "the query has to enforce the rule" argument
    # Maker::AttachToProject#model_owning makes about order(:id). `to_s` collapses both into a
    # string that matches no node, so the answer is the honest "isn't in your library" both actions
    # already have.
    def node_id_param
      params.require(:node_id).to_s
    end
  end
end
