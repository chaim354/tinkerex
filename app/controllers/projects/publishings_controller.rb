module Projects
  # The edit area's Publishing tab. Its form posts to ProjectsController#update, which renders this
  # controller's template again over a refusal (Projects::PublishingTab).
  class PublishingsController < ApplicationController
    include MemberScoped
    include PublishingTab

    before_action :set_project

    # GET /projects/:id/publishing — the edit area's Publishing tab (2026-10-26; spec
    # 2026-10-26-project-edit-area §3), the Publish panel's settings on a page of their own.
    #
    # THE FOLDER PATH COMES FROM THE TREE, NOT FROM ROOT + SLUG, for the reason projects/_publish
    # names it at all: permission is granted from the folder NODE (Maker::PublicProject#permits?), and
    # a discovered project keeps its folder's own name (`Projects/Desk Lamp`) where the slug is
    # `desk-lamp`. ONE query (Maker::LibraryTree loads the dirs), and no listing: this page shows no
    # files, so a Maker::ProjectFolderListing would walk and count a folder for one string. nil when
    # the project has no folder or it is in the trash — the partial then says "the project's library
    # folder", as the panel always did.
    def show
      load_publishing
    end
  end
end
