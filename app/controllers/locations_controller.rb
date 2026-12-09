# Locations: the same reference-list shape as Suppliers. A location can nest under another; its
# children and any item pointing at it are nullified on removal (CLAUDE.md §14d). The notes column
# is `description`, which the forms call Notes.
#
# A refusal re-renders with its errors and what was typed, 422, as Suppliers does.
class LocationsController < ApplicationController
  before_action :find_location, only: %i[edit update destroy]

  def index
    load_index
    # The add form's empty values, as SuppliersController#index's.
    @location = Location.new
  end

  def create
    @location = current_user.locations.new(location_params)
    if @location.save
      redirect_to locations_path, notice: "Added #{@location.name}."
    else
      load_index
      render :index, status: :unprocessable_entity
    end
  end

  def edit
    load_parents
  end

  def update
    if @location.update(location_params)
      redirect_to locations_path, notice: "Saved #{@location.name}."
    else
      load_parents
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    @location.destroy!
    redirect_to locations_path, notice: "Removed #{@location.name}."
  end

  private

  def load_index
    @locations = current_user.locations.includes(:parent).order(:name)
    # One grouped count, never one per row.
    @item_counts = current_user.inventory_items.group(:location_id).count
  end

  # A location's possible parents: every other location of this user's except its own descendants,
  # which would make a cycle the model refuses. Walked in memory off one pluck.
  def load_parents
    rows = current_user.locations.order(:name).pluck(:id, :name, :parent_id)
    children = rows.group_by(&:last)
    excluded = Set.new([ @location.id ])
    frontier = [ @location.id ]
    until frontier.empty?
      frontier = frontier.flat_map { |id| Array(children[id]).map(&:first) }.reject { |id| excluded.include?(id) }
      excluded.merge(frontier)
    end
    @parent_choices = rows.reject { |id, _, _| excluded.include?(id) }.map { |id, name, _| [ name, id ] }
  end

  # Scoped through current_user, never Location.find: a foreign id must 404.
  def find_location
    @location = current_user.locations.find(params[:id])
  end

  def location_params
    params.require(:location).permit(:name, :parent_id, :description)
  end
end
