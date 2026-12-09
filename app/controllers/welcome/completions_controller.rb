module Welcome
  # GET /welcome/:track/done — the wizard's Done step (WelcomeController's header).
  class CompletionsController < ApplicationController
    include Wizard

    # "Edit in <Addon>" on Done's file tiles, as Recent's tiles have it.
    include AddonOrigins

    # What Done lists. A project made a minute ago holds what was just uploaded, so this bounds an odd
    # case; it is not a page size.
    LANDED_LIMIT = 48

    before_action :set_project

    def show
      # THE CATALOG RUNS NOW ON THE 3D TRACK, NOT ON THE NEXT SCAN. On share and s3 a web upload is
      # catalogued by Library::ScanJob every 15 minutes, so an STL uploaded a moment ago would not be in
      # 3D models yet. The upload's filing sweep already moved it under models/ before the redirect
      # here, which is the order model-intake.md requires; Files::UnpackedFoldersController#create enqueues the
      # same job for the same reason. One per user, duplicates discarded, so a reload costs nothing.
      Maker::ModelIntakeJob.perform_later(user_id: current_user.id) if track == "models"
      @groups = landed_groups
      ids = @groups.values.flatten.map(&:node_id)
      @covers = Maker::Previews::ThumbnailMap.for(current_user, ids)
      @addon_origins = addon_origins_for(ids)
    end

    private

    # WHAT LANDED, grouped by the folder each file sits in. The project's ATTACHMENTS, because the
    # upload's filing sweep attaches before it moves (Maker::ProjectIntake), so an attachment is
    # exactly "a file this project holds", filed or not. A nil key is the project folder itself (a
    # README is never filed); it sorts first. Two queries, whatever the count.
    def landed_groups
      ids = @project.file_attachments.limit(LANDED_LIMIT).pluck(:node_id)
      nodes = current_user.nodes.present.where(node_id: ids, kind: "file").order(:name).to_a
      names = current_user.nodes.where(node_id: nodes.map(&:parent_node_id).uniq).pluck(:node_id, :name).to_h
      nodes.group_by { |node| node.parent_node_id == @project.folder_node_id ? nil : names[node.parent_node_id] }
           .sort_by { |folder, _| folder.to_s }.to_h
    end
  end
end
