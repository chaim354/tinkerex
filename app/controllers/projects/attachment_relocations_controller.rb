module Projects
  # Finish an attach whose auto-move hit a name collision: move the file into the project's folder
  # under a new name. The policy is Project::Attacher, reached through the project as
  # Projects::AttachmentsController reaches it.
  class AttachmentRelocationsController < ApplicationController
    include Attaching

    before_action :set_project

    # POST /projects/:project_id/attachments/relocate  { node_id, new_name? }
    #
    # `new_name` is server-suggested but comes back as a param, so Node::Move validates it and the
    # service maps every refusal to a symbol: a crafted name gets a flash, never a traversal or a 500.
    #
    # It takes a node_id, not the attachment id, but the service still requires the attachment to
    # exist (:not_attached): without it the file has not joined the project, and nothing says it
    # belongs in that folder.
    def create
      # `kind: "file"` is a guard. Both ids come from the request, and Node::Move has no cycle check,
      # so a crafted directory id could be moved under its own descendant (share, chunk_remote), and a
      # cycle in `nodes` makes tree walks spin, fatally on SQLite. A project folder only holds files,
      # so refusing directories is cheaper than detecting cycles. `.present` keeps out tombstones and
      # other tenants' nodes.
      node = current_user.nodes.present.find_by(node_id: node_id_param, kind: "file")
      return redirect_back_or_to(project_path(@project), alert: "That file isn't in your library.") unless node

      # Every symbol Project::Attacher#relocate can answer has a sentence. The `else` raises rather
      # than guessing: an unworded symbol is a programming error and should be loud.
      case @project.relocate(node, new_name: params[:new_name].presence)
      when :moved              then relocated notice: "Moved #{node.name} into #{@project.name}."
      when :already_there      then relocated notice: "#{node.name} is already in #{@project.name}."
      when :conflict           then relocated alert: "That name is taken too — left the file where it is."
      when :bad_name           then relocated alert: "That name isn't allowed — left the file where it is."
      when :unavailable        then relocated alert: "Couldn't move #{node.name} right now."
      when :not_attached       then relocated alert: "#{node.name} isn't attached to #{@project.name}."
      when :not_a_file         then relocated alert: "Only files can be moved into a project folder."
      when :model_bundle       then relocated alert: model_bundle_alert(node)
      when :attached_elsewhere then relocated alert: "#{node.name} belongs to another project, so it stays in that project's folder."
      else raise ArgumentError, "unhandled relocate outcome for node=#{node.node_id}"
      end
    end

    private

    # Back to where the button was pressed. Rails refuses a cross-host referer, so this cannot be an
    # open redirect, and the prompt stops rendering once its move has happened.
    def relocated(**flash_args)
      redirect_back_or_to project_path(@project), **flash_args
    end

    # Asks the service for the model rather than repeating its query. `&.` because the row can vanish
    # between the refusal and this sentence, and a flash must not 500.
    def model_bundle_alert(node)
      model = @project.model_owning(node)
      "#{node.name} is part of #{model&.title || 'a model'} — a model's files stay together in " \
        "the model's own folder."
    end
  end
end
