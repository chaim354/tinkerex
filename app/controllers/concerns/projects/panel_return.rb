module Projects
  # A failed first entry keeps its panel open. An empty on-demand panel is absent from the project
  # page unless the request opens it with ?add= (design-system.md rule 14), so a failed create
  # redirecting to the plain page would remove the form the maker was using. A failure redirect comes
  # back through here: the page with that panel opened, at its anchor. A success needs nothing.
  module PanelReturn
    private

    def project_panel_path(project, key) =
      project_path(project, add: key, anchor: ProjectsHelper::PANEL_ANCHORS.fetch(key))
  end
end
