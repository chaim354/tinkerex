class RepoHeadBlobsController < ApplicationController
  include LoadsLocalRepo

  # HEAD's version of one path, as text, for the browser to diff against the working tree. The
  # server ships two blobs and diffs neither — that is what deletes the server-side text diff
  # tinkerex#161 built (spec part 13).
  #
  # REJECTS, NEVER NORMALIZES, on §14b's rule for `key_for`. A `..` segment cannot escape a git
  # TREE (probed: `Rugged::TreeError: the path '..' does not exist in the given tree`), so this is
  # not the disclosure guard it looks like — it is the guard against `File.file?` below being
  # asked about somewhere outside the workdir. The real defect it closes is the DIRECTORY case:
  # `head_text_for("src")` looks up a tree and calls `.content` on it, which is
  # `NoMethodError: undefined method 'content' for an instance of Rugged::Tree` — a 500 off a
  # user-supplied param. Probed, not reasoned; the plan's version has it.
  def show
    rel = params[:path].to_s
    return head :bad_request unless safe_relative?(rel) && File.file?(File.join(@local.workdir, rel))

    render plain: @local.head_text_for(rel), content_type: "text/plain"
  end

  private

  def safe_relative?(rel)
    rel.present? && !rel.start_with?("/") && rel.split("/").none? { |s| s == ".." || s.empty? }
  end
end
