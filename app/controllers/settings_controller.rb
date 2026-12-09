# The settings hub. #show reads counts and the library folder's name and writes nothing; in
# particular it must not create a user's shelves or filing rules, which only the Shelves page seeds
# (Shelf::Catalog.ensure!). The theme is a cookie the client writes (design-system.md rule 7).
# The one write is #update, the account's version-stack default.
class SettingsController < ApplicationController
  def show
    # The chosen folder on share; what the library is on the other two backends.
    @library_fact =
      if Tinkerex::LibraryRoot.share?
        rel = Tinkerex::LibraryRoot.relative
        rel.present? ? "/#{rel}" : "whole folder"
      else
        capabilities.presignable? ? "server storage" : "sync server"
      end
    @shelf_count = Shelf.count_for(current_user)
    @supplier_count = current_user.suppliers.count
    @location_count = current_user.locations.count
    @tag_count = current_user.tags.count
    @device_count = current_user.devices.count
    # The Users row renders for an admin only, so only an admin pays for the count.
    @user_count = User.count if current_user.can_manage_accounts?
  end

  # PATCH /settings: the account's default for version stacks, which every project follows unless it
  # chose for itself (Project#stacking?). Only "1" and "0" write; the notice always states the
  # actual default, so the page never claims a change it did not make.
  def update
    value = params[:stack_versions].to_s
    current_user.update!(stack_versions: value == "1") if %w[0 1].include?(value)
    redirect_to settings_path,
                notice: (current_user.stack_versions ? "Versions stack by default." : "Versions don't stack by default.")
  end
end
