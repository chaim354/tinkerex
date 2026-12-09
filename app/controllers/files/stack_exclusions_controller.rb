module Files
  # Pull one file out of its version stack, and put it back. The row is StackExclusion, keyed by
  # node_id so a pulled-out file stays out through a rename or a move (§14b).
  #
  # Both answers go back to the page the button was on (the Library, a project panel, Search), so the
  # maker sees the result where they pressed. Both are idempotent, as the model's verbs are: neither
  # a second Pull out nor a Put back on a file never pulled out is an error.
  class StackExclusionsController < ApplicationController
    # POST /files/:node_id/stack_exclusion
    def create
      node = live_file
      return refuse if node.nil?

      StackExclusion.pull_out!(current_user, node.node_id)
      redirect_back_or_to file_path(node.node_id), notice: "Pulled #{node.name} out of its stack."
    end

    # DELETE /files/:node_id/stack_exclusion
    def destroy
      node = live_file
      return refuse if node.nil?

      StackExclusion.put_back!(current_user, node.node_id)
      redirect_back_or_to file_path(node.node_id), notice: "Put #{node.name} back in its stack."
    end

    private

    # A live file of this user, or nil: another user's node, a folder, a tombstone and a bogus id are
    # all "not in your library". Asked before the model's validation so the answer is a sentence.
    def live_file = current_user.nodes.present.find_by(node_id: params.require(:node_id).to_s, kind: "file")

    def refuse = redirect_back_or_to(files_path, alert: "That file isn't in your library.")
  end
end
