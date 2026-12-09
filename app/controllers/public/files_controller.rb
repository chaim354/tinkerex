module Public
  # GET /u/:handle/:slug/files/:id(/*filename): the bytes of one file a published project shows.
  # The page, embed, Measure poll and derived assets are the Public::Files:: controllers.
  #
  # The same delivery switch as the private page (FileDelivery, CLAUDE.md §14a), pointed at a node
  # the project permits rather than one the session owns. Permission is
  # `Project::Publication#deliverable!`, the same object the page asked, so this route never
  # delivers something the page would not have linked.
  #
  # The port is asked in the owner's name, never the visitor's: a visitor has no library.
  class FilesController < BaseController
    include FileDelivery

    def show
      pub = public_project!
      node = pub.deliverable!(params[:id])
      deliver_file(pub.owner, node, download: params[:download].present?)
    end
  end
end
