# frozen_string_literal: true

module McpServer
  module Tools
    # Projects: list, read, create, update. Never delete: archiving is update_project's `archived`.
    # A project is archived or it is not (2026-12-11); the `status` column's other values belong to
    # the v1 API and the desktop client, and no tool here reads or writes them.
    module Projects
      def self.all = [ ListProjects, GetProject, CreateProject, UpdateProject ]

      class ListProjects < McpServer::Tool
        tool_name "list_projects"
        description "List this user's projects, newest change first: slug, name, whether it is " \
                    "archived, kind, library folder path, open task count. Filter with archived " \
                    "(true or false) and/or a name substring. " \
                    "At most #{LIST_CAP} rows; truncated is true when there were more."
        input_schema(
          properties: {
            archived: { type: "boolean",
                        description: "true lists archived projects only, false leaves them out. " \
                                     "Omitted, both are listed." },
            q: { type: "string", maxLength: 80, description: "A substring of the name, case-insensitive." }
          },
          required: [], additionalProperties: false
        )
        reads!

        def self.perform(user, archived: nil, q: nil)
          scope = user.projects.order(updated_at: :desc, id: :desc)
          scope = scope.archived if archived == true
          scope = scope.where.not(status: "archived") if archived == false
          scope = scope.where("LOWER(name) LIKE ? ESCAPE '\\'", like(Project, q)) if q.present?
          rows, truncated = capped(scope)
          tree = user.library_tree
          open = user.tasks.open.where(taskable_type: "Project", taskable_id: rows.map(&:id))
                     .group(:taskable_id).count
          { projects: rows.map { |p| Render.project(p, tree:, open_tasks: open.fetch(p.id, 0)) }, truncated: }
        end
      end

      class GetProject < McpServer::Tool
        ENTRIES = 20

        tool_name "get_project"
        description "One project in full: description, whether it is archived, kind, visibility, " \
                    "folder path, its tasks (open first), the last #{ENTRIES} build-log entries newest first, its BOMs " \
                    "with line counts, and the files attached to it with their paths."
        input_schema(properties: { slug: { type: "string" } }, required: %w[slug], additionalProperties: false)
        reads!

        def self.perform(user, slug:)
          p = project!(user, slug)
          tree = user.library_tree
          tasks = p.tasks.reorder(Arel.sql("CASE status WHEN 'done' THEN 1 ELSE 0 END"), :position, :id).to_a
          entries = p.build_log_entries.reorder(logged_at: :desc, id: :desc).limit(ENTRIES)
                     .includes(:rich_text_body).to_a
          boms = p.boms.order(:id).to_a
          counts = BomLine.where(bom_id: boms.map(&:id)).group(:bom_id).count
          attachments = p.file_attachments.to_a
          nodes = user.nodes.present.where(node_id: attachments.map(&:node_id)).index_by(&:node_id)
          Render.project(p, tree:, open_tasks: tasks.count { |t| !t.done? }).merge(
            description: p.description,
            tasks: tasks.map { |t| Render.task(t, project: p) },
            build_log: entries.map { |e| Render.entry(e) },
            boms: boms.map { |b| Render.bom(b, lines: counts.fetch(b.id, 0)) },
            files: attachments.filter_map do |a|
              node = nodes[a.node_id] or next
              { path: LibraryPath.of(tree, node), name: node.name, role: a.role, label: a.label, node_id: node.node_id }
            end
          )
        end
      end

      class CreateProject < McpServer::Tool
        tool_name "create_project"
        description "Create a project. The slug is derived from the name. Its library folder " \
                    "Projects/<slug> is made too; if the library cannot be reached the project still " \
                    "exists and the answer carries a note."
        input_schema(
          properties: {
            name: { type: "string", minLength: 1, maxLength: 200 },
            description: { type: "string" },
            kind: { type: "string", enum: Project::KINDS }
          },
          required: %w[name], additionalProperties: false
        )
        writes!

        def self.perform(user, name:, description: nil, kind: nil)
          p = user.projects.create!({ name:, description:, kind: }.compact)
          note = ensure_folder(p)
          Render.project(p, tree: user.library_tree, open_tasks: 0)
                .merge(description: p.description, note: note).compact
        end

        # CreateProject's best effort, for its reason: the project exists
        # whether or not the library answered, and the folder is tried again on the next project
        # view. Only the two port failures are swallowed; anything else propagates.
        def self.ensure_folder(p)
          p.ensure_library_folder!
          nil
        rescue FileLayer::FetchError
          "The library could not be reached, so the project folder was not created yet. It is made " \
            "the next time the project is opened while the library is available."
        rescue FileLayer::UnsupportedOperation
          "The project folder could not be made in the library; a file or folder there may already " \
            "have its name. It is tried again each time the project is opened."
        end
      end

      class UpdateProject < McpServer::Tool
        tool_name "update_project"
        description "Change a project's name, description or kind; only the fields given change. " \
                    "archived true archives it (stamping archived_at) and false unarchives it. " \
                    "There is no delete."
        input_schema(
          properties: {
            slug: { type: "string" },
            name: { type: "string", minLength: 1, maxLength: 200 },
            description: { type: "string" },
            archived: { type: "boolean" },
            kind: { type: "string", enum: Project::KINDS }
          },
          required: %w[slug], additionalProperties: false
        )
        writes!(idempotent: true)

        def self.perform(user, slug:, name: nil, description: nil, archived: nil, kind: nil)
          p = project!(user, slug)
          p.update!({ name:, description:, kind: }.compact)
          # The model's own verbs, which stamp and clear archived_at (Project's before_save).
          # Unarchiving lands on "active", Project#unarchive!'s answer for the v1 vocabulary.
          p.archive! if archived == true && !p.archived?
          p.unarchive! if archived == false && p.archived?
          Render.project(p, tree: user.library_tree).merge(description: p.description)
        end
      end
    end
  end
end
