# Inventory on the web (stage 2, S2-3). Session-authed (§14d), on the same models and the same one
# door the v1 API uses: EVERY stock change is Maker::InventoryTransaction.apply!, and
# quantity_cached is never assigned here. The ledger is immutable — this controller has no
# transaction update or destroy, and config/routes.rb draws none.
class InventoryItemsController < ApplicationController
  include InventoryLedger

  QUERY_MAX = 80
  SORTS = {
    "name" => "LOWER(maker_inventory_items.name)",
    "quantity" => "maker_inventory_items.quantity_cached",
    "category" => "LOWER(maker_inventory_items.category)",
    "updated" => "maker_inventory_items.updated_at"
  }.freeze

  before_action :find_item, only: %i[show edit update destroy]

  def index
    items = current_user.maker_inventory_items.includes(:location, :supplier)
    @q = params[:q].to_s.strip.first(QUERY_MAX)
    if @q.present?
      like = "%#{Maker::InventoryItem.sanitize_sql_like(@q.downcase)}%"
      # THE COLUMNS ARE NAMED WITH THEIR TABLE, and it is not style: `tagged_with` below joins
      # maker_tags, which has a `name` of its own, so a bare `name` made a search inside a tag an
      # "ambiguous column name" 500.
      items = items.where("LOWER(maker_inventory_items.name) LIKE ? ESCAPE '\\' OR " \
                          "LOWER(maker_inventory_items.part_number) LIKE ? ESCAPE '\\'", like, like)
    end
    # `?tag=` (stage 2, S2-5): same tagged_with idiom as ModelsController/ProjectsController.
    @tag = params[:tag].presence
    items = items.tagged_with(@tag) if @tag
    @category = params[:category].presence
    items = items.where(category: @category) if @category
    @low = params[:low] == "1"
    items = items.low_stock if @low
    # `?supplier=` / `?location=` (UX audit 2026-11-01, E5): the Suppliers and Locations pages' item
    # counts link here. Composable facets, carried by every chip and sort header like `tag`, and
    # resolved THROUGH current_user, so a foreign or unknown id names nothing and narrows to nothing.
    # A non-String (a crafted `?supplier[a]=b`) is simply absent, as Files::ModelsController's are;
    # an id that resolves to nothing of this user's narrows to NOTHING, never to every item.
    supplier_id = params[:supplier].presence if params[:supplier].is_a?(String)
    location_id = params[:location].presence if params[:location].is_a?(String)
    if supplier_id
      @supplier = current_user.maker_suppliers.find_by(id: supplier_id)
      items = @supplier ? items.where(supplier_id: @supplier.id) : items.none
    end
    if location_id
      @location = current_user.maker_locations.find_by(id: location_id)
      items = @location ? items.where(location_id: @location.id) : items.none
    end
    # ANY FACET SET is what tells "nothing matches" from "nothing yet" in the empty state.
    @filtered = [ @q, @tag, @category, supplier_id, location_id ].any?(&:present?) || @low
    @sort = SORTS.key?(params[:sort]) ? params[:sort] : "name"
    @dir = params[:dir] == "desc" ? "desc" : "asc"
    @items = items.order(Arel.sql("#{SORTS[@sort]} #{@dir}"), :id).to_a
    @categories = current_user.maker_inventory_items.where.not(category: [ nil, "" ]).distinct.order(:category).pluck(:category)
    # Tags in use across the user's items, for the filter chips in the toolbar's span.chips --
    # ONE query. Mirrors ProjectsController#index's @project_tags.
    @item_tags = current_user.maker_tags.joins(:taggings)
                             .where(maker_taggings: { taggable_type: "Maker::InventoryItem" })
                             .distinct.order(:name).pluck(:name)
    @low_count = current_user.maker_inventory_items.low_stock.count
  end

  def show
    # A door may preselect the reason (Recent\x27s "Restock" lands on a composer set to Restocked);
    # anything outside ADJUST_REASONS falls back to Consumed rather than echoing the param.
    reason = params[:reason].to_s
    @adjust = { reason: Maker::InventoryTransaction::ADJUST_REASONS.include?(reason) ? reason : "consumed" }
    load_ledger
  end

  def new
    @item = current_user.maker_inventory_items.new(unit: "each")
  end

  def edit
  end

  # `initial_quantity` is a FORM-ONLY field, never assigned to the model (it is not in
  # `item_params`'s permit list) — an initial balance is posted through the SAME ledger door as
  # every other stock change, never written to quantity_cached directly.
  def create
    @item = current_user.maker_inventory_items.new(item_params)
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

  # `release_bom_lines` (Maker::InventoryItem, CLAUDE.md §14d) hands any BOM line pointing at this
  # item a free-text `part_name` BEFORE the pointer is dropped; `dependent: :delete_all` on
  # `transactions` removes the ledger row-level (never record-level — the ledger's before_destroy
  # would raise on anything else, see that association's comment).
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

    Maker::InventoryTransaction.apply!(item:, user: current_user, delta: raw, reason: "initial")
  rescue ActiveRecord::RecordInvalid
    nil
  end

  # The v1 API's own permit list (V1::Maker::InventoryItemsController#item_params) is the web
  # form's field list too — one vocabulary for what an inventory item's facts are.
  # `quantity_cached` is deliberately ABSENT: the balance is never assigned directly, only ever
  # moved by Maker::InventoryTransaction.apply!.
  def item_params
    params.require(:inventory_item).permit(
      :name, :part_number, :category, :unit, :min_quantity, :unit_cost,
      :location_id, :supplier_id, :notes, :tag_list
    )
  end
end
