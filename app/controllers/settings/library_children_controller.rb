module Settings
  class LibraryChildrenController < ApplicationController
    include Settings::LibraryGates

    # Skipped as on Settings::LibraryController, whose change form this serves.
    skip_before_action :require_library_folder!
    before_action :require_share!
    before_action :require_admin!

    # GET /settings/library/children?parent=<relative> -> the chooser's JSON, in the shape
    # lib/file_chooser.js already consumes ({parent, crumbs, entries: [{node_id, name, kind}]}), with
    # the path relative to the mount standing in for node_id. Directory names under the mount, never
    # files and never contents; on share every account sees the one library already.
    def index
      listing = Tinkerex::LibraryRoot.children(params[:parent])
      render json: {
        parent: listing.parent,
        crumbs: crumbs(listing.parent),
        entries: listing.entries.map { |rel| { node_id: rel, name: File.basename(rel), kind: "dir" } },
        truncated: listing.truncated
      }
    rescue Tinkerex::LibraryRoot::Invalid => e
      render json: { error: e.message }, status: :unprocessable_entity
    end

    private

    def crumbs(rel)
      segments = rel.split("/")
      segments.each_index.map { |i| { node_id: segments[0..i].join("/"), name: segments[i] } }
    end
  end
end
