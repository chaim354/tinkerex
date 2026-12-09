module Projects
  # Attach an existing library file to a project, or detach it. Finishing an attach whose auto-move
  # hit a name collision is Projects::AttachmentRelocationsController.
  #
  # The policy lives in Project::Attacher, not here, so every attach door applies the same rules (on
  # a file's first project, relocate it into the project's folder; a model's file brings its whole
  # bundle and moves nothing).
  #
  # Ownership is a database fact (current_user.nodes), not a FileLayer.stat check, so an unmounted
  # backend cannot block attaching a file the user owns. No capability gate even though it moves
  # bytes: every backend has a move, so there is nothing to 501.
  #
  # #create also answers JSON, for the chunk_remote inline upload (uploader_controller.js), which
  # uploads via /files/{begin,finalize}_upload and then posts the node_id here.
  class AttachmentsController < ApplicationController
    include Attaching

    before_action :set_project, only: %i[new create]

    RECENT_LIMIT = 40

    # The picker: search by name plus recent files. `ESCAPE '\'` is required because SQLite has no
    # default LIKE escape, so sanitize_sql_like's backslash would match literally and "100%" would
    # find nothing. Each row says where the file is and whether attaching will move it, so
    # same-named files can be told apart.
    def new
      scope = current_user.nodes.present.where(kind: "file")
      scope = scope.where("name LIKE ? ESCAPE '\\'", "%#{ActiveRecord::Base.sanitize_sql_like(params[:q])}%") if params[:q].present?
      @results = scope.order(updated_at: :desc).limit(RECENT_LIMIT).to_a
      @rows = @project.attach_picker_rows(@results)
      @thumbs = Previews::ThumbnailMap.for(current_user, @results.map(&:node_id))
    end

    # POST /projects/:project_id/attachments  { node_id }
    # POST /attachments                       { project_id, node_id, return_to? }
    #
    # "Attached implies in the project folder" is not an invariant: the model importer attaches to a
    # Model elsewhere and does not move, and Project::Attacher#refusal_for holds the exceptions.
    def create
      node = current_user.nodes.present.find_by(node_id: node_id_param)
      unless node
        return respond_to do |format|
          format.html { redirect_to not_found_return_path, alert: "That file isn't in your library." }
          format.json { render json: { error: "not_found" }, status: :not_found }
        end
      end

      result = @project.attach(node)

      respond_to do |format|
        format.html { redirect_to attach_redirect_path(node, conflict_id(result)), notice: attach_notice(node, result) }
        # 200, not 201, when the attachment already existed: the dedupe created nothing. `relocation`
        # tells the JSON caller what the HTML flash says. No caller reads either yet; they are kept
        # because the honest answer is cheap.
        format.json { render json: attach_json(node, result), status: result.created ? :created : :ok }
      end
    end

    # Removes the reference only; the library file is untouched.
    def destroy
      att = current_user.file_attachments.find(params[:id])
      project = att.attachable
      name = current_user.nodes.where(node_id: att.node_id).pick(:name) || "the file"
      owner = project.try(:name) || project.try(:title)
      att.destroy!
      redirect_back_or_to project_path(project), notice: owner ? "Detached #{name} from #{owner}." : "Detached #{name}."
    end

    private

    # The service decides and the controller words it, so a change of copy cannot change a rule.
    def attach_notice(node, result)
      if result.model
        count = result.attachments.size
        return "Attached #{count} #{'file'.pluralize(count)} from #{result.model.title}."
      end

      case result.relocation
      when :moved
        "Attached #{node.name} and moved it into #{@project.name}."
      when :conflict
        # Says in words what ?move_conflict=<id> shows as a rename prompt, because the flash is read
        # first and the prompt alone would let a collision look like an ordinary attach.
        "Attached #{node.name} — #{@project.name} already has a file with that name, so it stayed put."
      when :unavailable, :bad_name
        # One sentence for both: the name is the node's own, so there is nothing for the user to fix.
        "Attached #{node.name} — couldn't move it into the project folder right now."
      else
        # nil (never tried: a directory, or a file another project claims) and :already_there.
        "Attached #{node.name}."
      end
    end

    def attach_json(node, result)
      # Never nil: either path's attachments include this node's own row.
      att = result.attachments.find { |a| a.node_id == node.node_id }
      { node_id: att.node_id, role: att.role, relocation: result.relocation }
    end

    def conflict_id(result)
      result.attachments.first.id if result.relocation == :conflict
    end

    # Not file_path: the node just failed to resolve, so the file page would 404 and take the alert
    # with it. The library browser is the nearest page that renders.
    def not_found_return_path
      %w[file library].include?(params[:return_to]) ? files_path : new_project_attachment_path(@project)
    end

    # `return_to` is an allowlisted flag, never a URL, so it cannot become an open redirect. "file" is
    # the file page; "library" returns to the file's folder with it selected, except on a move
    # conflict, whose prompt the Library does not render, so that falls back to the file page.
    # Anything else is the project page. A collision rides back as ?move_conflict=<attachment id>
    # for MoveConflicts to render.
    #
    # `node.parent_node_id` is the post-move parent, because Node::Move reloads the node it was handed.
    def attach_redirect_path(node, conflict_id)
      case params[:return_to]
      when "library"
        return file_path(node.node_id, move_conflict: conflict_id) if conflict_id
        files_path(folder: node.parent_node_id, selected: node.node_id)
      when "file"
        file_path(node.node_id, move_conflict: conflict_id)
      else
        project_path(@project, move_conflict: conflict_id)
      end
    end
  end
end
