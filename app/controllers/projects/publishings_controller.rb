module Projects
  # The edit area's Publishing tab. Its form posts to ProjectsController#update, which renders this
  # controller's template again over a refusal (Projects::PublishingTab).
  class PublishingsController < ApplicationController
    include MemberScoped
    include PublishingTab

    before_action :set_project

    # GET /projects/:id/publishing: the Publish settings on a page of their own.
    #
    # The folder path comes from the tree, not root plus slug: permission is granted from the folder
    # node (Project::Publication#permits?), and a discovered project keeps its folder's own name where
    # the slug differs. One query and no listing, since this page shows no files. nil when there is no
    # folder or it is in the trash; the partial then says "the project's library folder".
    def show
      load_publishing
    end
  end
end
