# One page per tag: everything wearing it, grouped by kind. Read-only.
class TagsController < ApplicationController
  # Each group's fetch is capped; past the cap a group shows its total and a "See all" link into
  # that kind's own index, which accepts `?tag=`.
  GROUP_CAP = 100

  # `noun` is what the subtitle counts in ("2 projects · 1 3D model").
  def show
    @tag = current_user.tags.find_by!(name: params[:name].to_s.strip.downcase)
    # `catalogued`, as search and the 3D models view use, so "See all" lands on a view that agrees
    # with the count.
    models = capped_group("3D models", :model, current_user.models.catalogued.tagged_with(@tag.name).order(:title),
                          files_models_path(tag: @tag.name), noun: "3D model")
    # A model row names its folder, as in search: one design catalogued from three files is three
    # rows titled alike. One pluck of the user's folders.
    if models[:records].any?
      tree = current_user.library_tree
      models[:folders] = helpers.result_folders(Model.placements(current_user, models[:records], tree:), tree:)
    end
    @groups = [
      capped_group("Projects", :project, current_user.projects.tagged_with(@tag.name).order(:name),
                   projects_path(tag: @tag.name), noun: "project"),
      models,
      # Items carry tags too, but the web has no item page to link to, so only what the web can
      # navigate to is listed.
      capped_group("Inventory", :inventory_item, current_user.inventory_items.tagged_with(@tag.name).order(:name),
                   inventory_items_path(tag: @tag.name), noun: "inventory item")
    ]
  end

  private

  # Up to GROUP_CAP records; the exact total costs a second query only when the fetch hit the cap.
  def capped_group(title, kind, scope, more_path, noun:)
    records = scope.limit(GROUP_CAP).to_a
    total = records.size == GROUP_CAP ? scope.count : records.size
    { title:, kind:, records:, total:, more_path:, noun: }
  end
end
