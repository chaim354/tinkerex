module Projects
  # The drawer's two conversions, both read-only: a draft in, YAML out (this controller), and YAML
  # in, a draft with notes and errors out (Projects::LayoutDraftsController). Save is
  # PanelsController#update. Project::LayoutDocument is the one grammar all three share, which is why
  # the browser never parses or emits YAML itself.
  class LayoutTextsController < ApplicationController
    include LayoutScoped

    def create
      doc = document
      result = doc.from_draft(parsed_draft)
      text = doc.to_yaml(result.ok? ? result.draft : doc.draft, project_name: @project.name)
      # A draft the document refuses (only sendable by hand) still gets YAML, but not silently: the text
      # is the last saved layout, and its first line says why it is not the page on screen.
      text = "# The page holds an entry that cannot be saved yet (#{result.errors.first}); this is the last saved layout.\n#{text}" unless result.ok?
      render plain: text, content_type: "text/plain"
    end
  end
end
