module Welcome
  # GET /welcome/:track/files — the wizard's Files step (WelcomeController's header).
  class FilesController < ApplicationController
    include Wizard

    # The extensions whose shelf the Files step names, read from the user's own filing rules so a
    # renamed shelf shows its new name (Maker::FilingRules; Settings → Shelves).
    NAMED_EXTS = %w[svg lbrn2 pdf stl].freeze

    before_action :set_project

    # Upload is this page's one action, aimed at the project's folder and pointed back at Done
    # (FolderDestination#use_upload_return: the share/s3 form's allowlisted `return_to` flag, the chunk
    # uploader's redirectUrl). The folder is ensured best-effort first, as ProjectsController#show
    # does: a create whose folder failed gets another try on every visit, and a port failure renders
    # the folder-pending state instead of a 500.
    def show
      @folder = project_folder
      if @folder
        use_folder_destination(@folder.node_id, path: Maker::LibraryTree.new(current_user).path_for(@folder.node_id),
                                                primary: true)
        use_upload_return("welcome_#{track}", url: welcome_done_path(track:, project: @project.slug))
      end
      rules = Maker::FilingRules.for(current_user)
      @shelves = NAMED_EXTS.index_with { |ext| rules.fetch(ext, Maker::ProjectFolders::OTHER) }
    end

    private

    def project_folder
      @project.ensure_library_folder!(current_user)
    rescue StandardError
      nil
    end
  end
end
