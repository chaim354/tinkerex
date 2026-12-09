module Projects
  # The releases panel's two write doors. Plain forms and redirects, no turbo_stream: a release is cut
  # rarely, so there is no repaint worth avoiding.
  #
  # There is no `update` on purpose. A release records a moment, so it is removed and remade rather
  # than edited; an edited version or changelog would describe a snapshot that was never taken.
  # `Project#release!` (Release::Snapshot) is the one door that writes one.
  #
  # A refusal answers 422 with the composer open, its error inside and everything posted still filled
  # in (Projects::ComposerRefusal), rather than an empty form under a toast.
  class ReleasesController < ApplicationController
    include Projects::ComposerRefusal

    # The picker sends one field for two facts, because a <select> cannot set a second field without
    # JS: `"<repo node_id>:<tag>"`, since a folder may hold several repositories. Splitting on the
    # first colon is unambiguous: a node_id is a UUID on every backend and a git ref name cannot
    # contain a colon. An explicit `release[repo_node_id]` still wins; the encoding is the picker's
    # convenience, not the endpoint's shape.
    def create
      project = current_user.projects.find_by!(slug: params[:project_id])
      attrs = params.require(:release).permit(:version, :git_tag, :repo_node_id, :notes)
      git_tag, repo_node_id = split_tag(attrs[:git_tag], attrs[:repo_node_id])
      result = project.release!(version: attrs[:version], notes: attrs[:notes], git_tag:, repo_node_id:)
      redirect_to project_path(project), notice: created_notice(result, git_tag)
    rescue ActiveRecord::RecordInvalid => e
      # The version's uniqueness and format live on Release.
      refuse(project, attrs, "Release not added: #{e.record.errors.full_messages.to_sentence}.")
    rescue Release::Snapshot::TagNotFound => e
      # Nothing to clean up: the snapshot resolves the tag before it opens its transaction.
      refuse(project, attrs, "Release not added: #{e.message}.")
    end

    # Scoped to this user's releases, so a foreign id 404s (CLAUDE.md §8). No bytes are touched: a
    # release records references, so destroying one leaves every file where it is.
    def destroy
      release = current_user.releases.find(params[:id])
      project = release.project
      version = release.version
      release.destroy!
      redirect_to project_path(project), notice: "Removed release #{version}."
    end

    private

    # The composer again, open, holding what was posted. The tag goes back exactly as posted, so the
    # same option is selected or the same text is in the field. An unsaved Release carries the
    # version and notes so the rich-text field can re-render from the form's object.
    def refuse(project, attrs, error)
      repos = project.release_tags(capabilities:, listing: project.folder_listing)
      draft = Release.new(version: attrs[:version], notes: attrs[:notes])
      refuse_in_composer(project, id: "release-composer", partial: "projects/release_composer",
                         locals: { project:, repos:, draft:, tag: attrs[:git_tag], error: },
                         title: "Add a release")
    end

    def split_tag(git_tag, repo_node_id)
      return [ git_tag.presence, repo_node_id.presence ] if repo_node_id.present?

      id, colon, tag = git_tag.to_s.partition(":")
      return [ git_tag.presence, nil ] if colon.empty?

      [ tag.presence, id.presence ]
    end

    # Names the file count, and says when a tag was recorded rather than verified (a library that is
    # not a local folder has no repository this process can read, §14a), when a folder past the
    # snapshot's cap was truncated, and how many unreadable files were left out. Those otherwise look
    # identical on the page.
    def created_notice(result, git_tag)
      unverified = git_tag.present? && !result.tag_verified
      notes = []
      notes << "tag recorded, not verified" if unverified
      notes << "first #{result.file_count} of a larger folder" if result.truncated
      notes << "#{result.skipped} #{'file'.pluralize(result.skipped)} the library could not read, left out" if result.skipped.positive?
      "Added release #{result.release.version} with #{result.file_count} #{'file'.pluralize(result.file_count)}" \
        "#{" (#{notes.join('; ')})" if notes.any?}."
    end
  end
end
