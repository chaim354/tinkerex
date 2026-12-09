module Welcome
  # GET /welcome/:track/files: the wizard's Files step.
  class FilesController < ApplicationController
    include Wizard

    # The extensions whose shelf the step names, read from the user's own filing rules so a renamed
    # shelf shows its new name.
    NAMED_EXTS = %w[svg lbrn2 pdf stl].freeze

    before_action :set_project

    # Upload is this page's one action, aimed at the project's folder and returning to Done. The
    # folder is ensured best-effort first, as on the project page: a port failure renders the
    # folder-pending state instead of a 500.
    def show
      @folder = project_folder
      if @folder
        use_folder_destination(@folder.node_id, path: current_user.library_tree.path_for(@folder.node_id),
                                                primary: true)
        use_upload_return("welcome_#{track}", url: welcome_done_path(track:, project: @project.slug))
      end
      rules = current_user.filing_rule_lookup
      @shelves = NAMED_EXTS.index_with { |ext| rules.fetch(ext, Project::Folders::OTHER) }
    end

    private

    def project_folder
      @project.ensure_library_folder!(current_user)
    rescue StandardError
      nil
    end
  end
end
