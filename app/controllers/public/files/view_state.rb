module Public
  module Files
    # EVERYTHING A VISITOR'S FILE PAGE SHOWS, shared by its two renderings:
    # Public::Files::ViewsController (the page) and Public::Files::EmbedsController (its preview area
    # alone, in a File block's frame). It lives here rather than in app/controllers/concerns/ because
    # this directory is what architecture_invariants_test.rb scans for session reads, and this code
    # runs on a visitor's request.
    #
    # THE PAGE AND THE BYTES ASK ONE OBJECT (stage 4, S4-5). The page permits through the same
    # `Maker::PublicProject#deliverable!` Public::FilesController#show does — not a second check that
    # agrees today — so a page that renders is a page whose viewer's fetch will succeed, and a node
    # with no page has no bytes either.
    #
    # NO SESSION, NO CAPABILITY GATE, NO EDITING. The viewer partials take every URL as a strict local
    # (app/views/files/viewers/), which is what lets these controllers hand them public routes without
    # any of them knowing which page they are on; `editable: false` is what keeps `codeview` and not
    # `editor` on a visitor's page, and `save: false` is what keeps the Measure bar's two library
    # saves off a page with nowhere to save to.
    module ViewState
      extend ActiveSupport::Concern
      include FilePreview

      private

      # EVERYTHING Views#show AND Embeds#show SHOW, asked once in one place.
      def load_view_state
        @pub = public_project!
        @node = @pub.deliverable!(params[:id])
        owner = @pub.owner
        @info = FileLayer.current.stat(owner, node_id: @node.node_id)
        # WHICH VIEWER, AND THE BOARD IF THIS IS ONE: FilePreview#viewer_for, the ONE answer the
        # maker's page asks too (F-S10-2), in the OWNER's name — only the URL builder is public.
        # `layer_url_for` answers nil for a node this project does not permit, and every Gerber arm
        # drops a nil, so a board renders without a layer the byte route would refuse rather than
        # linking a visitor at a 404. For the zip's OWN entry it asks the `permits?` `deliverable!`
        # just answered: one more query on a zip's page, constant, and the price of one builder.
        @kind, @gerber_layers, @gerber_single =
          viewer_for(user: owner, node: @node, url: ->(n) { @pub.layer_url_for(n) })
        # ONE MAP FOR ONE NODE, not the project page's: `Maker::PublicProject#thumbs` covers everything
        # that page paints, entry photos and image blocks out of `page_nodes` included, and loading
        # `page_nodes` here would pull the build log, the BOM and every release onto a page that shows
        # one file. `.for` backfills, which is what makes a poster appear on a file nobody has opened
        # before — the same write-on-GET the public project page already does.
        @thumbnail = Maker::Previews::ThumbnailMap.for(owner, [ @node.node_id ]).thumb(@node.node_id)
        # A ZIP'S LISTING (in `viewer_for`) AND A 3MF's MANIFEST ARE EACH ONE BOUNDED PORT READ in the
        # OWNER's name, judged on the catalog's `size` column BEFORE any read and cached by content
        # token, nil included. That bound is what makes them safe on a route a stranger can issue.
        @viewer_manifest = Maker::ThreeMfManifest.for(user: owner, node: @node)
        enqueue_geometry(owner) if @kind == :measure
        # AN HTML FILE RUNS IN THE SANDBOXED FRAME, under a token naming this PROJECT, so the door
        # re-asks `permits?` for the page and every file it loads (Maker::HtmlSandbox).
        @html_frame_url = @pub.sandbox_url_for(@node) if @info&.content_token && Maker::FileAttachment.html?(@node.name)
      end

      # ONE JOB PER (node, content token, renderer build), plus at most one per STALLED_AFTER window
      # for a row whose job was lost — and `retry_failed: false` is what makes that true rather than
      # "one job per page view": `Enqueue.call`'s default resets a `failed` row to pending and
      # re-enqueues whenever it is called, which on a door a stranger can issue is a doomed render per
      # reload. ONE CALL, because this door does nothing with the row: `call` asks `needs_job?` of it,
      # so a current row costs the same single query the `current_preview` guard that stood here did.
      # That guard returned on ANY current row, which is why a visitor's Measure view could spin over
      # a lost job for good. `FileViewer#current_thumbnail` keeps the two-step because it
      # RETURNS the row, including one for a name no renderer claims, where `call` answers nil.
      def enqueue_geometry(owner)
        token = @info&.content_token
        return if token.blank?

        Maker::Previews::Enqueue.call(user: owner, node_id: @node.node_id, name: @node.name,
                                      version_id: token, kind: "geometry", retry_failed: false)
      rescue FileLayer::NotFound, FileLayer::FetchError
        nil
      end
    end
  end
end
