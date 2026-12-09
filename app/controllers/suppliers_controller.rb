# Suppliers: a reference list with an inline add, an edit page, and Remove. Removing a supplier
# never locks the rows that pointed at it: Supplier nullifies them (CLAUDE.md §14d).
#
# A refusal re-renders with its errors and what was typed, 422, never a redirect that drops input.
class SuppliersController < ApplicationController
  before_action :find_supplier, only: %i[edit update destroy]

  def index
    load_index
    # A bare record, not `current_user.suppliers.new`, which would sit in the association's loaded
    # target for the rest of the request.
    @supplier = Supplier.new
  end

  def create
    @supplier = current_user.suppliers.new(supplier_params)
    if @supplier.save
      redirect_to suppliers_path, notice: "Added #{@supplier.name}."
    else
      load_index
      render :index, status: :unprocessable_entity
    end
  end

  def edit; end

  def update
    if @supplier.update(supplier_params)
      redirect_to suppliers_path, notice: "Saved #{@supplier.name}."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    @supplier.destroy!
    redirect_to suppliers_path, notice: "Removed #{@supplier.name}."
  end

  private

  def load_index
    @suppliers = current_user.suppliers.order(:name)
    # One grouped count, never `supplier.inventory_items.count` per row in the view.
    @item_counts = current_user.inventory_items.group(:supplier_id).count
  end

  # Scoped through current_user, never Supplier.find: a foreign id must 404.
  def find_supplier
    @supplier = current_user.suppliers.find(params[:id])
  end

  def supplier_params
    params.require(:supplier).permit(:name, :url, :notes)
  end
end
