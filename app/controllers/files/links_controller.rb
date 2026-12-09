module Files
  # The two hand-set file links: "This came from …" and "Add a photo of this".
  #
  # One action for both kinds, and the direction is decided here. The URL's node is the subject, the
  # page you are standing on, and `kind` says which end of the pair it is: a `derived_from` subject
  # is the derived file, a `photo_of` subject is the file depicted. Letting the form post `from`/`to`
  # would let one control write a link the other page renders backwards, undetectably.
  #
  # Ownership is this door's question, not the model's: both nodes resolve through
  # `current_user.nodes.present`, so another user's node is not found and a link into a tombstone is
  # refused. A link whose end dies later is hidden by the page and reaped by FileAttachment::Reaper.
  class LinksController < ApplicationController
    # POST /files/:node_id/links { kind, other_node_id }
    def create
      subject = current_user.nodes.present.find_by(node_id: params.require(:node_id))
      return refuse(files_path, "That file isn't in your library.") if subject.nil?

      kind = params[:kind].to_s
      return refuse(file_path(subject.node_id), "That isn't a kind of link.") unless
        FileLink::KINDS.include?(kind)

      other = current_user.nodes.present.find_by(node_id: params[:other_node_id].to_s, kind: "file")
      return refuse(file_path(subject.node_id), "Pick a file in your library.") if other.nil?
      # The picker's extension filter is only a courtesy (lib/file_chooser.js); this is the refusal.
      return refuse(file_path(subject.node_id), "Only an image can be a photo of a file.") if
        kind == "photo_of" && FileAttachment.role_for(other.name) != "image"

      from, to = kind == "photo_of" ? [ other.node_id, subject.node_id ]
                                    : [ subject.node_id, other.node_id ]
      link = current_user.file_links.new(from_node_id: from, to_node_id: to, kind:)
      return refuse(file_path(subject.node_id), link.errors.full_messages.to_sentence) unless link.save

      respond_to do |f|
        f.html { redirect_to file_path(subject.node_id), notice: "Linked #{other.name}." }
        f.json { render json: { id: link.id }, status: :created }
      end
    rescue ActiveRecord::RecordNotUnique
      # Already linked is the request's intent satisfied, not an error. The unique index decides,
      # not a `validates :uniqueness`, which would add a query and still lose a double-click race.
      respond_to do |f|
        f.html { redirect_to file_path(params[:node_id]), notice: "Already linked." }
        f.json { head :ok }
      end
    end

    # DELETE /file_links/:id
    def destroy
      link = current_user.file_links.find(params[:id])
      # Back to the page the button was on, which may be either end; the view sends it as `from`.
      node_id = current_user.nodes.present.exists?(node_id: params[:from]) ? params[:from] : link.from_node_id
      # The notice names the other end: that is what left the list.
      other_id = node_id == link.from_node_id ? link.to_node_id : link.from_node_id
      other = current_user.nodes.find_by(node_id: other_id)&.name || "the file"
      link.destroy!
      redirect_to file_path(node_id), notice: "Unlinked #{other}."
    end

    private

    def refuse(path, message)
      respond_to do |f|
        f.html { redirect_to path, alert: message }
        f.json { render json: { error: message }, status: :unprocessable_entity }
      end
    end
  end
end
