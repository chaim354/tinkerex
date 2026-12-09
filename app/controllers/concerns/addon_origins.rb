# The "Edit in <addon>" link for a page of library nodes: the controller half of AddonFile::Origin,
# shared by every action that renders files.
#
# Order matters: the cheap indexed query first, and the Registry (a cached manifest fetch over HTTP)
# only if that query found something, so an addon-source outage never slows the Files page of a user
# with no addon output. addon_origin_surfaces_test.rb pins this with a counting double; a raising
# double would be swallowed, because `Registry.manifests` rescues StandardError.
module AddonOrigins
  extend ActiveSupport::Concern

  private

  # Returns { node_id => { url:, label:, title:, state: } }, with no key for a node no addon produced
  # or whose addon this deployment no longer serves. A missing key renders no data attribute, which
  # is how a surface opts out of the right-click entry.
  #
  # `label` is built here once, so the four surfaces that show it cannot drift (§14d). A built Addon
  # always has a title (Registry::REQUIRED), so the label is never empty.
  def addon_origins_for(node_ids)
    origins = AddonFile.origins_for(user: current_user, node_ids:)
    return {} if origins.empty?

    addons = Addons::Registry.all
    origins.filter_map { |node_id, state|
      link = AddonFile.origin_link_for(state, addons:)
      next if link.nil?

      [ node_id, { url: link[:url], label: "Edit in #{link[:title]}", title: link[:title], state: } ]
    }.to_h
  end
end
