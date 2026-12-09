module Projects
  # What the two attach doors share: the project by `:project_id`, whose Project::Filing methods
  # reach the one policy object (Project::Attacher), and the node id read off the request.
  module Attaching
    private

    def set_project
      @project = current_user.projects.find_by!(slug: params[:project_id])
    end

    # `node_id` must be a bare string. `node_id[a]=b` arrives as Parameters and `find_by` raises a
    # TypeError (a 500), and `node_id[]=x` becomes an unordered `IN (…) LIMIT 1`. `to_s` turns both
    # into a string that matches no node, so the answer is the ordinary "isn't in your library".
    def node_id_param
      params.require(:node_id).to_s
    end
  end
end
