module Projects
  # The wiring table's three write doors. Create is nested; update/destroy are shallow. Plain forms
  # and redirects on success, no turbo_stream: connections change rarely.
  #
  # A refusal keeps what was typed, 422 either way: a refused create comes back as the open composer
  # (Projects::ComposerRefusal), a refused row edit as the table with that row holding the typed
  # values and its error.
  class ConnectionsController < ApplicationController
    include Projects::ComposerRefusal

    def create
      project = current_user.projects.find_by!(slug: params[:project_id])
      next_pos = (project.connections.maximum(:position) || -1) + 1
      connection = project.connections.new(connection_params.merge(user: current_user, position: next_pos))
      if connection.save
        redirect_back_or_to project_path(project),
          notice: "Added #{connection.from_label} → #{connection.to_label}."
      else
        refuse_in_composer(project, id: "wiring-composer", partial: "projects/wiring_composer",
                           locals: { project:, draft: connection, error: refusal(connection) },
                           title: "Add a connection")
      end
    end

    # Scoped to this user's connections, so a foreign id 404s (CLAUDE.md §8).
    def update
      connection = current_user.connections.find(params[:id])
      if connection.update(connection_params)
        redirect_back_or_to project_path(connection.project),
          notice: "Saved #{connection.from_label} → #{connection.to_label}."
      else
        refuse_row(connection)
      end
    end

    def destroy
      connection = current_user.connections.find(params[:id])
      project = connection.project
      label = "#{connection.from_label} → #{connection.to_label}"
      connection.destroy!
      redirect_back_or_to project_path(project), notice: "Removed #{label}."
    end

    private

    def connection_params
      params.require(:connection).permit(:from_label, :to_label, :wire, :note)
    end

    def refusal(connection) = "Not added: #{connection.errors.full_messages.to_sentence}."

    # The whole table, with the refused row as typed: a row's fields live in the table and its form
    # outside it, so the panel is the smallest thing that holds both. It takes locals, so it needs no
    # page behind it. The other rows render as saved.
    def refuse_row(connection)
      project = connection.project
      error = "Not saved: #{connection.errors.full_messages.to_sentence}."
      locals = { project:, connections: project.connections.to_a, editable: true, layout: project.panel_layout,
                 drafts: { connection.id => connection }, row_errors: { connection.id => error } }
      respond_to do |format|
        format.html do
          @project = project
          render "projects/composer_page", locals: { partial: "projects/wiring", locals:, title: "Wiring" },
                                           status: :unprocessable_entity
        end
        format.turbo_stream do
          render turbo_stream: turbo_stream.replace("project-wiring", partial: "projects/wiring", locals:),
                 status: :unprocessable_entity
        end
      end
    end
  end
end
