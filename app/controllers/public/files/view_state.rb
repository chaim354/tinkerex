module Public
  module Files
    # Everything a visitor's file page shows, shared by the page (ViewsController) and its preview
    # area alone (EmbedsController). It lives here, not in concerns/, because this directory is what
    # architecture_invariants_test.rb scans for session reads.
    #
    # The page permits through the same `Project::Publication#deliverable!` as the bytes, so a page
    # that renders is a page whose viewer can fetch, and a node with no page has no bytes.
    #
    # No session, no capability gate, no editing. The viewer partials take every URL as a local, so
    # they can be handed public routes; `editable: false` and `save: false` keep the editor and the
    # Measure bar's saves off a visitor's page.
    module ViewState
      extend ActiveSupport::Concern
      include FilePreview

      private

      def load_view_state
        @pub = public_project!
        @node = @pub.deliverable!(params[:id])
        owner = @pub.owner
        @info = FileLayer.current.stat(owner, node_id: @node.node_id)
        # The same viewer answer the maker's page gets, in the owner's name; only the URL builder is
        # public. `layer_url_for` answers nil for a node this project does not permit, and a nil
        # layer is dropped, so a board never links a visitor at a 404.
        @kind, @gerber_layers, @gerber_single =
          viewer_for(user: owner, node: @node, url: ->(n) { @pub.layer_url_for(n) })
        # One node's thumbnail, never the project page's map (which would load the whole page's
        # rows). `.for` backfills, so a poster appears on a file nobody has opened.
        @thumbnail = Previews::ThumbnailMap.for(owner, [ @node.node_id ]).thumb(@node.node_id)
        # A zip's listing and a 3MF's manifest are each one port read, bounded on the catalog's size
        # before reading and cached by content token. That bound is what makes them safe on a route
        # a stranger can call.
        @viewer_manifest = ThreeMfManifest.for(user: owner, node: @node)
        enqueue_geometry(owner) if @kind == :measure
        # An HTML file runs in the sandboxed frame under a token naming this project, so every file it
        # loads is re-checked with `permits?` (HtmlSandbox).
        @html_frame_url = @pub.sandbox_url_for(@node) if @info&.content_token && FileAttachment.html?(@node.name)
      end

      # One job per (node, content, renderer build), plus one per stall window for a lost job.
      # `retry_failed: false` matters: the default re-enqueues a failed row on every call, which on a
      # door a stranger can reload is a doomed render per reload.
      def enqueue_geometry(owner)
        token = @info&.content_token
        return if token.blank?

        Previews::Enqueue.call(user: owner, node_id: @node.node_id, name: @node.name,
                                      version_id: token, kind: "geometry", retry_failed: false)
      rescue FileLayer::NotFound, FileLayer::FetchError
        nil
      end
    end
  end
end
