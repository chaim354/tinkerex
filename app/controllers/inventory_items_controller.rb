# Inventory on the web. Every stock change goes through InventoryTransaction.apply!, the same door
# the v1 API uses, and quantity_cached is never assigned here. The ledger is immutable: there is no
# transaction update or destroy, and the routes draw none.
class InventoryItemsController < ApplicationController
  include InventoryLedger

  QUERY_MAX = 80
  SORTS = {
    "name" => "LOWER(inventory_items.name)",
    "quantity" => "inventory_items.quantity_cached",
    "category" => "LOWER(inventory_items.category)",
    "updated" => "inventory_items.updated_at"
  }.freeze

  before_action :find_item, only: %i[show edit update destroy]

  def index
    items = current_user.inventory_items.includes(:location, :supplier)
    @q = params[:q].to_s.strip.first(QUERY_MAX)
    if @q.present?
      like = "%#{InventoryItem.sanitize_sql_like(@q.downcase)}%"
      # Table-qualified columns, not style: `tagged_with` below joins tags, which has a `name` too.
      items = items.where("LOWER(inventory_items.name) LIKE ? ESCAPE '\\' OR " \
                          "LOWER(inventory_items.part_number) LIKE ? ESCAPE '\\'", like, like)
    end
    @tag = params[:tag].presence
    items = items.tagged_with(@tag) if @tag
    @category = params[:category].presence
    items = items.where(category: @category) if @category
    @low = params[:low] == "1"
    items = items.low_stock if @low
    # `?supplier=` and `?location=` are resolved through current_user: a foreign or unknown id
    # narrows to nothing, never to every item. A non-String is ignored.
    supplier_id = params[:supplier].presence if params[:supplier].is_a?(String)
    location_id = params[:location].presence if params[:location].is_a?(String)
    if supplier_id
      @supplier = current_user.suppliers.find_by(id: supplier_id)
      items = @supplier ? items.where(supplier_id: @supplier.id) : items.none
    end
    if location_id
      @location = current_user.locations.find_by(id: location_id)
      items = @location ? items.where(location_id: @location.id) : items.none
    end
    # Tells "nothing matches" from "nothing yet" in the empty state.
    @filtered = [ @q, @tag, @category, supplier_id, location_id ].any?(&:present?) || @low
    @sort = SORTS.key?(params[:sort]) ? params[:sort] : "name"
    @dir = params[:dir] == "desc" ? "desc" : "asc"
    @items = items.order(Arel.sql("#{SORTS[@sort]} #{@dir}"), :id).to_a
    @categories = current_user.inventory_items.where.not(category: [ nil, "" ]).distinct.order(:category).pluck(:category)
    # Tags in use across the user's items, for the filter chips: one query.
    @item_tags = current_user.tags.joins(:taggings)
                             .where(taggings: { taggable_type: "InventoryItem" })
                             .distinct.order(:name).pluck(:name)
    @low_count = current_user.inventory_items.low_stock.count
  end

  def show
    # A link may preselect the reason; anything outside ADJUST_REASONS falls back to Consumed rather
    # than echoing the param.
    reason = params[:reason].to_s
    @adjust = { reason: InventoryTransaction::ADJUST_REASONS.include?(reason) ? reason : "consumed" }
    load_ledger
  end

  def new
    @item = current_user.inventory_items.new(unit: "each")
  end

  def edit
  end

  # `initial_quantity` is form-only and not permitted: an initial balance is posted through the
  # ledger like every other stock change, never written to quantity_cached.
  def create
    @item = current_user.inventory_items.new(item_params)
    if @item.save
      post_initial_quantity!(@item)
      redirect_to inventory_item_path(@item), notice: "Added #{@item.name}."
    else
      render :new, status: :unprocessable_entity
    end
  end

  def update
    if @item.update(item_params)
      redirect_to inventory_item_path(@item), notice: "Saved #{@item.name}."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  # InventoryItem copies its name into any BOM line pointing at it before the pointer is dropped
  # (CLAUDE.md §14d), and deletes its ledger rows with delete_all, since a ledger row refuses
  # record-level destruction.
  def destroy
    name = @item.name
    @item.destroy!
    redirect_to inventory_items_path, notice: "Deleted #{name}."
  end

  private

  # An amount the ledger refuses (zero, not a number, non-finite, out of range) posts nothing and the
  # item stands, exactly as a blank one does: the field is optional, and the create already succeeded.
  def post_initial_quantity!(item)
    raw = params.dig(:inventory_item, :initial_quantity)
    return if raw.blank?

    InventoryTransaction.apply!(item:, user: current_user, delta: raw, reason: "initial")
  rescue ActiveRecord::RecordInvalid
    nil
  end

  # The same fields as V1::InventoryItemsController#item_params. `quantity_cached` is absent on
  # purpose: only InventoryTransaction.apply! moves the balance.
  def item_params
    params.require(:inventory_item).permit(
      :name, :part_number, :category, :unit, :min_quantity, :unit_cost,
      :location_id, :supplier_id, :notes, :tag_list
    )
  end
end
