# Where every link on a public page points: the byte, view, embed, preview, sandbox and layer URLs
# a visitor follows, each carrying `link_params` so an unlisted project's token rides along.
module Project::Publication::Links
  extend ActiveSupport::Concern

  # What every link this page renders must carry for an unlisted project: the token is the
  # credential, so a link without it leads to a 404 (Public::BaseController#public_project!).
  # Empty for a public project, so the same call site works for both.
  def link_params = project.unlisted? ? { k: project.unlisted_token } : {}

  # `filename:` rides the route's optional glob so the URL's own trailing extension is the real
  # one: KiCanvas reads a file's type off the URL, not the bytes. `download: true`
  # adds the ?download=1 the delivery concern turns into an attachment.
  def file_url_for(node_id, filename: nil, download: false)
    params = link_params
    params = params.merge(download: 1) if download
    Rails.application.routes.url_helpers.public_file_path(handle, project.slug, node_id, filename:, **params)
  end

  # The bare preview area of a file's public page, which a File block frames. Same link_params.
  def embed_url_for(node_id)
    Rails.application.routes.url_helpers.public_file_embed_path(handle, project.slug, node_id, **link_params)
  end

  # An HTML file's sandbox frame, for a visitor. The token names this project, so the door re-asks
  # `permits?` for the page and every file it loads, and stops answering once the project is
  # unpublished. No link_params: the token is the credential, and an unlisted project's `k` must not
  # ride into a URL the page's own scripts can read.
  def sandbox_url_for(node)
    token = HtmlSandbox.token_for(owner:, node:, project:)
    Rails.application.routes.url_helpers.sandbox_path(token, node.name)
  end

  # The view page's URL, separate from #file_url_for rather than a flag on it: Readme resolves a
  # README's links and `<img src>` through #file_url_for, so a flag defaulting the wrong way would
  # point every inline image at an HTML page. Same link_params.
  def view_url_for(node_id)
    Rails.application.routes.url_helpers.public_file_view_path(handle, project.slug, node_id,
                                                               **link_params)
  end

  # A derived asset's URL (the thumbnail by default, or the Measure payload). It goes through
  # Public::Files::PreviewsController, which asks `deliverable!` and redirects to an expiring
  # service URL, so a file's picture dies with the project's publication; never `url_for(asset)`,
  # which outlives it. Same link_params.
  def preview_url_for(node_id, kind: "thumbnail")
    Rails.application.routes.url_helpers.public_file_preview_path(handle, project.slug, node_id, kind,
                                                                  **link_params)
  end

  # The visitor's picture of a file, the public twin of ProjectsHelper#maker_image_link: a picture
  # file is its byte URL, any other file its ready thumbnail, and nil while none is ready. Which
  # files are pictures is `Readme::Live.picture?`'s one answer, so the pages cannot disagree.
  def image_url_for(node_id)
    row = listing.row_for(node_id)
    return file_url_for(node_id) if row.nil? || Readme::Live.picture?(row.node.name)

    thumbs.thumb(node_id)&.showable? ? preview_url_for(node_id) : nil
  end

  # One layer's fetch URL for a .gbrjob's board, or nil for a sibling this project does not permit:
  # the board renders without it rather than handing out a URL the byte route would refuse.
  # `permits?` is the same call #deliverable! makes, so the two cannot disagree.
  def layer_url_for(node)
    permits?(node) ? file_url_for(node.node_id, filename: node.name) : nil
  end
end
