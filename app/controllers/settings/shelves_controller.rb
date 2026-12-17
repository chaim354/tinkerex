module Settings
  # The shelves: one card per folder the intake sweep files into under Projects/<project>/, with its
  # extensions, its default view on a project page, and its group. The extension chips post to
  # FilingRulesController. Touches only shelves, shelf_groups and filing_rules: no port, nothing to gate.
  #
  # A refusal re-renders the page (Settings::ShelvesPage), the refused record in its own form.
  class ShelvesController < ApplicationController
    include Settings::ShelvesPage

    def index
      load_shelves_page
    end

    def create
      shelf = current_user.shelves.new(name: params.require(:shelf).permit(:name)[:name],
                                             position: next_position)
      if shelf.save
        redirect_to settings_shelves_path, notice: "Added the shelf #{shelf.name}/."
      else
        @new_shelf = shelf
        render_shelves_refusal
      end
    end

    # The view and the group, never the name: a shelf's name is a folder inside every project on
    # disk, and renaming it would mean moving folders.
    def update
      shelf = current_user.shelves.find(params[:id])
      if shelf.update(params.require(:shelf).permit(:default_view, :shelf_group_id))
        redirect_to settings_shelves_path, notice: "Saved the shelf #{shelf.name}/."
      else
        @failed_shelf = shelf
        render_shelves_refusal
      end
    end

    # The rules go with the shelf, in one transaction: a rule naming a folder with no shelf would
    # recreate the shelf on the next visit (Shelf::Catalog.ensure!). Its extensions then file into
    # `other`, which is why `other` cannot be removed. Its refusal is a redirect: nothing was typed.
    def destroy
      shelf = current_user.shelves.find(params[:id])
      if shelf.fallback?
        return redirect_to settings_shelves_path,
                           alert: "#{shelf.name}/ is where files with no shelf go, so it can't be removed."
      end

      Shelf.transaction do
        current_user.filing_rules.where(folder: shelf.name).delete_all
        shelf.destroy!
      end
      redirect_to settings_shelves_path,
                  notice: "Removed the shelf #{shelf.name}/. Its extensions file into other now."
    end

    private

    def next_position = (current_user.shelves.maximum(:position) || -1) + 1
  end
end
