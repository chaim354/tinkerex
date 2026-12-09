# WHERE EVERY LINK ON A PUBLIC PAGE POINTS: the byte, view, embed, preview, sandbox and layer URLs
# a visitor follows, each carrying `link_params` so an unlisted project's token rides along.
# Moved out of app/models/project/publication.rb verbatim.
module Project::Publication::Links
  extend ActiveSupport::Concern

  # What EVERY link this page renders must carry for an unlisted project: the token IS the
  # credential, so a link without it leads to a 404 (Public::BaseController#public_project!).
  # Empty for a public project, so the same call site works for both.
  def link_params = project.unlisted? ? { k: project.unlisted_token } : {}

  # `filename:` rides the route's optional glob so the URL's own trailing extension is the real
  # one — KiCanvas reads a file's type off the URL, not the bytes (S3-2's rule). `download: true`
  # adds the ?download=1 the delivery concern turns into an attachment.
  def file_url_for(node_id, filename: nil, download: false)
    params = link_params
    params = params.merge(download: 1) if download
    Rails.application.routes.url_helpers.public_file_path(handle, project.slug, node_id, filename:, **params)
  end

  # THE VIEW PAGE'S URL, beside #file_url_for's byte URL (stage 4, S4-5). Same link_params, same
  # reason: on an unlisted project the token IS the credential and a link without it is a 404.
  # SEPARATE FROM #file_url_for RATHER THAN A FLAG ON IT, because the two answer different
  # questions and one of them is load-bearing elsewhere — Readme resolves a README's `<a>`
  # AND its `<img src>` through #file_url_for, so a flag defaulting the wrong way would point
  # every inline README image at an HTML page.
  # THE BARE PREVIEW AREA OF A FILE'S PUBLIC PAGE (2026-11-19, embedded files), which a File block
  # frames. The view URL's twin, with the same link_params for the same reason.
  def embed_url_for(node_id)
    Rails.application.routes.url_helpers.public_file_embed_path(handle, project.slug, node_id, **link_params)
  end

  # AN HTML FILE'S SANDBOX FRAME, for a visitor (2026-11-19, embedded files). The token names this
  # PROJECT, which is what makes the door re-ask `permits?` for the page and every file it loads,
  # and stop answering the moment the project is unpublished (HtmlSandbox). No link_params:
  # the token itself is the credential, and an unlisted project's `k` must not ride into a URL the
  # page's own scripts can read.
  def sandbox_url_for(node)
    token = HtmlSandbox.token_for(owner:, node:, project:)
    Rails.application.routes.url_helpers.sandbox_path(token, node.name)
  end

  def view_url_for(node_id)
    Rails.application.routes.url_helpers.public_file_view_path(handle, project.slug, node_id,
                                                               **link_params)
  end

  # A DERIVED ASSET'S URL — the thumbnail by default, or the Measure payload — beside the byte and
  # view URLs above (hardening, 2026-09-08; tinkerex#278). It names Public::Files::PreviewsController,
  # which asks `deliverable!` and then redirects to a service URL that expires, so the picture of a
  # file dies with the project's publication instead of outliving it the way `url_for(asset)` did.
  # Same link_params, same reason as its two siblings.
  def preview_url_for(node_id, kind: "thumbnail")
    Rails.application.routes.url_helpers.public_file_preview_path(handle, project.slug, node_id, kind,
                                                                  **link_params)
  end

  # THE VISITOR'S PICTURE OF A FILE, BY NODE (2026-11-05, live regions; spec §5) — the public twin
  # of ProjectsHelper#maker_image_link: a picture file is its byte URL, any other file its READY
  # thumbnail through the preview route, and nil (the picture is dropped) while none is ready.
  # WHICH FILES ARE PICTURES IS `Readme::Live.picture?`'s ONE ANSWER — the inline-image
  # list plus SVG — shared with the `image` emitter and the maker's arm, so the file, the maker's
  # page and a visitor's cannot disagree about which files draw from their own bytes.
  def image_url_for(node_id)
    row = listing.row_for(node_id)
    return file_url_for(node_id) if row.nil? || Readme::Live.picture?(row.node.name)

    thumbs.thumb(node_id)&.showable? ? preview_url_for(node_id) : nil
  end

  # ONE LAYER'S FETCH URL FOR A .gbrjob's BOARD, filtered by THIS project's permission (stage 4,
  # S4-5). The sibling walk itself is FilePreview's, shared with the maker's own page; what is
  # public here is only the URL builder, which answers nil for a sibling the project does not
  # permit — so a job file sitting next to a layer that is somehow outside the folder renders the
  # board WITHOUT it rather than handing a visitor a URL the byte route would refuse. `permits?`
  # is the same call #deliverable! makes, which is what keeps the two from disagreeing.
  def layer_url_for(node)
    permits?(node) ? file_url_for(node.node_id, filename: node.name) : nil
  end
end
