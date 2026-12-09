module Projects
  # A refused composer keeps what was typed: the error and every posted field come back in the open
  # composer instead of an empty form under a toast.
  #
  # Two answers, both 422, and the client picks:
  #   turbo_stream -> replace the composer alone, by its id. Nothing else re-renders, so a draft in
  #     another panel survives too. Turbo applies a stream whatever the status.
  #   html -> projects/composer_page renders the same partial on a page of its own. The no-JS path.
  #
  # The composer is re-rendered, never the hub: the hub's data is ProjectsController#show's, and a
  # second copy here would drift. Each composer partial takes its own locals and reads no page ivar
  # for that reason.
  module ComposerRefusal
    private

    # `id` is the composer's element id (the partial sets the same one); `title` heads the html page.
    def refuse_in_composer(project, id:, partial:, locals:, title:)
      locals = locals.merge(open: true)
      respond_to do |format|
        format.html do
          @project = project
          render "projects/composer_page", locals: { partial:, locals:, title: }, status: :unprocessable_entity
        end
        format.turbo_stream do
          render turbo_stream: turbo_stream.replace(id, partial:, locals:), status: :unprocessable_entity
        end
      end
    end
  end
end
