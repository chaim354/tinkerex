# Pin and unpin a folder in the sidebar's Places. Both redirect to the folder, so the maker sees the
# sidebar change where they are. `destroy` finds within current_user, so another user's pin is a
# 404, never a delete.
class PinsController < ApplicationController
  def create
    pin = current_user.pins.new(node_id: params[:node_id].to_s)
    if pin.save
      redirect_to files_path(folder: pin.node_id), notice: "Pinned #{folder_name(pin.node_id)} to the sidebar."
    else
      redirect_back fallback_location: files_path, alert: pin.errors.full_messages.to_sentence
    end
  rescue ActiveRecord::RecordNotUnique
    # A double-click races the uniqueness check into the (user_id, node_id) index. The folder is
    # pinned, so answer as if this request did it rather than 500.
    redirect_to files_path(folder: params[:node_id].to_s), notice: "Pinned #{folder_name(params[:node_id].to_s)} to the sidebar."
  end

  def destroy
    pin = current_user.pins.find_by!(node_id: params[:id].to_s)
    pin.destroy!
    redirect_to files_path(folder: pin.node_id), notice: "Unpinned #{folder_name(pin.node_id)} from the sidebar."
  end

  private

  # Scoped through current_user; a pin whose folder row is gone still answers, without a name.
  def folder_name(node_id) = current_user.nodes.find_by(node_id:)&.name || "the folder"
end
