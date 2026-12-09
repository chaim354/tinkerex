module Projects
  # PATCH /projects/:project_id/readme: the project folder's own README, written from the project page.
  #
  # The one exception to "no repository, no editing" (docs/invariants/git-editing.md), confined by
  # shape rather than by a check: it takes no node id, name or parent. It asks the project's listing
  # which row is the README (Readme.row_in) and writes that, or creates NAMES.first. No parameter can
  # point it at another file.
  #
  # A save redirects to the page so the card is redrawn. A refusal answers 422 with the editor open,
  # holding the draft and saying what went wrong (Projects::ComposerRefusal), so nothing typed is
  # lost. The stale refusal keeps the token it was posted with, so a second Save is refused again
  # rather than overwriting a version the maker has not seen.
  #
  # The save expands the README's live regions (Readme::Live, `:file` mode) before writing; it is
  # the only writer of that snapshot.
  class ReadmesController < ApplicationController
    include Projects::ComposerRefusal

    STALE = "This README changed since you opened it, so nothing was saved. Your draft is below; " \
            "copy what you need, then reload the page to see the current version.".freeze
    REMOVED = "This README was removed since you opened it, so nothing was saved. Your draft is " \
              "below; copy what you need, then reload the page.".freeze

    def update
      project = current_user.projects.find_by!(slug: params[:project_id])
      listing = project.folder_listing
      draft = params[:content].to_s
      row = listing.available? ? Readme.row_in(listing.loose) : nil
      return refuse(project, row, draft, "This project has no folder in the library yet, so the README has nowhere to go.", listing:) unless listing.available?
      # A blank body is refused, the server half of the editor's disabled textarea: without
      # JavaScript the buffer is empty, and a Save would blank the README. Removing it is a delete.
      return refuse(project, row, draft, "A README needs some text. To remove it, delete the file in the Library.", listing:) if draft.strip.empty?
      return refuse(project, row, draft, "This README is too large to edit here.", listing:) if
        row && row.node.size.to_i > FilesController::EDITABLE_MAX_BYTES

      # Every live region is regenerated from current data before the bytes go down. The cap is
      # checked on the expanded text, because that is what lands; a refusal hands back what the
      # maker typed, never the expansion.
      context = Readme::Live::Context.new(user: current_user, project:, listing:)
      body = Readme::Live.expand(draft, context:, mode: :file)
      return refuse(project, row, draft, "This README is too large to edit here once its live tables are filled in.", listing:) if
        body.bytesize > FilesController::EDITABLE_MAX_BYTES

      result = current_user.save_library_file(
        node: row&.node, parent_node_id: listing.folder_id,
        name: Readme::NAMES.first, body:, base_token: params[:base_token],
        # A pending edit only when the folder itself is the working tree. A repository nested in the
        # folder has its own README and commit box, and this door never touches it.
        repo_root_node_id: (listing.folder_id if listing.root_repo?)
      )
      # Node::TextSave answers :conflict for both stale and removed; the sentence says which.
      return refuse(project, row, draft, result.error == Node::TextSave::REMOVED ? REMOVED : STALE, listing:) unless result.ok

      redirect_to project_path(project), notice: "Saved the README."
    rescue FileLayer::UnsupportedOperation
      # The clobber refusal (§14a): a README appeared between render and Save. Refused, never
      # replaced, because the maker has not seen what is there.
      refuse(project, row, draft, "A README appeared while you were writing, so nothing was saved. " \
                                  "Your draft is below; copy what you need, then reload the page to see it.", listing:)
    rescue FileLayer::FetchError
      # The adapter's message is for an operator; the maker is told to try again, draft in hand.
      refuse(project, row, draft, "The library could not be reached, so nothing was saved. Try again in a moment.", listing:)
    end

    private

    # The editor again, open, holding the draft and the token it was posted with. `row` is the README
    # this door resolved (nil when none), so the editor names the same file the panel does; `listing`
    # feeds its Insert menu.
    def refuse(project, row, body, error, listing:)
      refuse_in_composer(project, id: "readme-editor", partial: "projects/readme_editor",
                         locals: { project:, row:, draft: body, base_token: params[:base_token].to_s, error:, listing: },
                         title: row ? "Edit the README" : "Write a README")
    end
  end
end
