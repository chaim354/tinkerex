class RepoHeadBlobsController < ApplicationController
  include LoadsLocalRepo

  # HEAD's version of one path, as text, for the browser to diff against the working tree. The
  # server ships blobs and never diffs.
  #
  # Rejects, never normalizes (§14a's rule for `key_for`). The path check keeps `File.file?` from
  # being asked about anything outside the workdir; the file check refuses a directory, whose tree
  # has no `.content` and would 500.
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
