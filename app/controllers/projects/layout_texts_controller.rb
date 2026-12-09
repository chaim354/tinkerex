module Projects
  # THE DRAWER'S TWO CONVERSIONS (2026-09-09, the page editor; spec §5). Both are READ-ONLY: a draft
  # in, YAML out (this controller); YAML in, a draft plus notes and errors out
  # (Projects::LayoutDraftsController). Neither touches the column — Save is
  # PanelsController#update's document branch — and Project::LayoutDocument is the one grammar the
  # three share, which is why the browser never parses or emits YAML itself (spec decision 2).
  #
  # `yaml` for a draft that does not validate answers the CURRENT layout's text rather than an
  # error, because the only way to send one is by hand, and the honest answer to "show me the YAML"
  # is still some YAML.
  class LayoutTextsController < ApplicationController
    include LayoutScoped

    def create
      doc = document
      result = doc.from_draft(parsed_draft)
      text = doc.to_yaml(result.ok? ? result.draft : doc.draft, project_name: @project.name)
      # A DRAFT THE DOCUMENT REFUSES STILL GETS SOME YAML, BUT NOT SILENTLY (found in review): the
      # text is the last saved layout, and its first line says why it is not the page on screen.
      text = "# The page holds an entry that cannot be saved yet (#{result.errors.first}); this is the last saved layout.\n#{text}" unless result.ok?
      render plain: text, content_type: "text/plain"
    end
  end
end
