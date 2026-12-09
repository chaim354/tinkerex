module Public
  # GET /u/:handle/:slug/feed(.atom): one published project's build log and releases as Atom.
  #
  # The same door as the page (`public_project!`), so a feed can never get around the visibility
  # rule. An unlisted project's token rides every URL the feed emits (`link_params`), or a reader
  # following its links would get a 404.
  #
  # `@page_url` is built here, not in Project::Publication: `_url` helpers need a request, since
  # `default_url_options` is configured for the mailer only.
  class FeedsController < BaseController
    def show
      @pub = public_project!
      @page_url = public_project_url(@pub.handle, @pub.project.slug, **@pub.link_params)
      @items = @pub.feed_items(page_url: @page_url)
    end
  end
end
