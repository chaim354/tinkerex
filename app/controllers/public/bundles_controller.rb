module Public
  # GET /u/:handle/:slug/bundle(.json): the manifest a visitor's browser builds a zip from.
  #
  # Rails never zips bytes: a server-side bundle would read every file (a billed download on s3, a
  # WAN stream per file on chunk_remote) for a request any visitor can issue (§15). So this lists the
  # page's own public download URLs, and bundle_controller.js zips them in the browser.
  #
  # No view file, so the controller's own test can read the shape.
  class BundlesController < BaseController
    def show
      pub = public_project!
      project = pub.project

      render json: {
        name: project.name,
        handle: pub.handle,
        slug: project.slug,
        generated_at: Time.current.iso8601,
        # The listing's cap, reported rather than hidden (Project::Publication#bundle_files).
        truncated: pub.listing.truncated?,
        # Through `bundle_path_for`, like every other path here, so it names the real zip entry.
        readme_path: pub.readme_row && pub.bundle_path_for(pub.readme_row.node_id),
        # Null when the maker hid the BOM panel, matching Public::BomsController's 404, so the
        # manifest never advertises a URL that refuses. Absent, not empty: an empty CSV would still
        # publish a parts list the maker chose to hide. The README renders outside the panels, so
        # it has nothing to hide with.
        bom_csv_url: (public_bom_path(pub.handle, project.slug, **pub.link_params) if pub.panel_visible?("bom")),
        files: pub.bundle_files.map { |f| { path: f.path, size: f.size, url: f.url } }
      }
    end
  end
end
