module Projects
  # Finish an attach whose auto-move hit a name collision: move the file into the project's folder
  # under a new name. Split out of Projects::AttachmentsController; the policy is still
  # Maker::AttachToProject, reached through Projects::Attaching exactly as that controller reaches it.
  class AttachmentRelocationsController < ApplicationController
    include Attaching

    before_action :set_project

    # POST /projects/:project_id/attachments/relocate  { node_id, new_name? }
    #
    # The "Move it in as …" button on the collision prompt — the retry for the one
    # Projects::AttachmentsController#create outcome that leaves something for the user to decide. `new_name` is SERVER-SUGGESTED
    # (Maker::MoveNode.available_name labels the button), but it comes back as a request param, so
    # MoveNode validates its shape, its length and its type, and the service maps every refusal to
    # a symbol: a crafted name gets a flash, never a traversal and never a 500.
    #
    # IT TAKES A node_id, NOT THE ATTACHMENT ID the prompt was built from — the attach is already
    # committed and all that is left is the move — but the service still REQUIRES the attachment to
    # exist (:not_attached). An earlier draft of this comment argued the opposite, that a stale
    # prompt should "still finish the move it offered rather than 404 on a row nobody needs". That
    # was wrong twice over: without an attachment the file has not joined the project, so there is
    # no rule saying it belongs in that folder, and the endpoint created Projects/<slug> as a side
    # effect of being POSTed to.
    def create
      # kind: "file" IS A GUARD, NOT A FILTER. Projects::AttachmentsController#create reaches the
      # move behind the service's own `node.file?` rule, but here BOTH ids come from the request — and Maker::MoveNode
      # deliberately has no cycle check (see its header). A crafted node_id naming a DIRECTORY would
      # move a dir under its own descendant on share and chunk_remote (s3 alone refuses it, via
      # movable_file!), and a cycle in `nodes` makes an unbounded tree walk spin — fatal on SQLite,
      # which has no statement timeout (the walks here are depth-capped or cycle-guarded for exactly
      # this reason: ProjectIntake's cap, Maker::LibraryTree#path_for). The web rename/move doors
      # refuse directories too (FileRenaming::FOLDERS_NOT_YET); a project folder only ever holds
      # files, so refusing is cheaper than detecting. (The service answers :not_a_file for the same
      # input; this stops it a query earlier and with the plainer sentence.)
      #
      # `current_user.nodes.present` is the rest of it: another tenant's node and a tombstone both
      # resolve to nil here, so neither reaches the service at all.
      node = current_user.nodes.present.find_by(node_id: node_id_param, kind: "file")
      return redirect_back_or_to(project_path(@project), alert: "That file isn't in your library.") unless node

      # EVERY SYMBOL Maker::AttachToProject#relocate CAN ANSWER HAS A SENTENCE. The `else` raises
      # rather than guessing: a symbol nobody worded is a programming error, and the loud version
      # is the one that gets fixed (the same argument LibraryCapabilities makes for leaving
      # NotImplementedError un-rescued).
      service = attach_to_project
      case service.relocate(node, new_name: params[:new_name].presence)
      when :moved              then relocated notice: "Moved #{node.name} into #{@project.name}."
      when :already_there      then relocated notice: "#{node.name} is already in #{@project.name}."
      when :conflict           then relocated alert: "That name is taken too — left the file where it is."
      when :bad_name           then relocated alert: "That name isn't allowed — left the file where it is."
      when :unavailable        then relocated alert: "Couldn't move #{node.name} right now."
      when :not_attached       then relocated alert: "#{node.name} isn't attached to #{@project.name}."
      when :not_a_file         then relocated alert: "Only files can be moved into a project folder."
      when :model_bundle       then relocated alert: model_bundle_alert(node, service)
      when :attached_elsewhere then relocated alert: "#{node.name} belongs to another project, so it stays in that project's folder."
      else raise ArgumentError, "unhandled relocate outcome for node=#{node.node_id}"
      end
    end

    private

    # Land back where the button was pressed. `redirect_back_or_to` is the house pattern in
    # Projects::AttachmentsController (#destroy uses it) and needs no `return_to` plumbing: Rails refuses a cross-host
    # referer by default, so it cannot become an open redirect. Returning to the page the prompt
    # was on is safe now that the prompt stops rendering once the move it offered has happened.
    def relocated(**flash_args)
      redirect_back_or_to project_path(@project), **flash_args
    end

    # Asks the SERVICE for the model rather than re-running its query here: that duplication is
    # what this whole refactor removed. `&.` because the row can vanish between the refusal and
    # this sentence, and a flash must not 500.
    def model_bundle_alert(node, service)
      model = service.model_owning(node)
      "#{node.name} is part of #{model&.title || 'a model'} — a model's files stay together in " \
        "the model's own folder."
    end
  end
end
