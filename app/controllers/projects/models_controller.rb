module Projects
  # The add-model picker: search by title, or the most recently changed with no query. Each result
  # posts to Models::ProjectsController#create, the one attach door, with `return_to=project`.
  #
  # Catalogued only: a dismissed auto model was removed from the catalog by the maker, and listing it
  # here would bring it back through a side door. An archived project gets an explanation, not a list
  # of Attach buttons that would all be refused.
  class ModelsController < ApplicationController
    RECENT_LIMIT = 40

    # GET /projects/:project_id/models/new?q=
    def new
      @project = current_user.projects.find_by!(slug: params[:project_id].to_s)
      @archived = @project.status == "archived"
      @results = []
      return if @archived

      # SearchController's idiom. `ESCAPE '\'` is required: SQLite has no default LIKE escape, so
      # sanitize_sql_like's backslash would match literally and "50%" would find nothing. LOWER on
      # both sides because Postgres LIKE is case-sensitive.
      @q = params[:q].to_s.strip.first(SearchController::QUERY_MAX).presence
      scope = current_user.models.catalogued
      # Model#hollow? spelled in SQL (an auto model with no file rows), and it must stay equal to the
      # predicate. #create refuses a hollow model, and filtering in Ruby after the LIMIT would let
      # hollow rows push real models off the page.
      filed = current_user.file_attachments.where(attachable_type: "Model").select(:attachable_id)
      scope = scope.where.not(origin: "auto").or(scope.where(id: filed))
      scope = scope.where("LOWER(title) LIKE ? ESCAPE '\\'", "%#{Model.sanitize_sql_like(@q.downcase)}%") if @q
      # `includes(:file_attachments)`: the cover and the card facts below both read the loaded rows.
      @results = scope.includes(:file_attachments).order(updated_at: :desc, id: :desc).limit(RECENT_LIMIT).to_a
      # Formats, folder and cover picture, so same-titled models can be told apart. Constant queries.
      @facts = Model.card_facts(current_user, @results)
      @thumbs = Previews::ThumbnailMap.for(current_user, @results.filter_map(&:cover_node_id))
    end
  end
end
