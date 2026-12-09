# The addons a lazy menu frame may link to — shared by Tools::NewMenusController and
# Tools::OpenWithMenusController.
module AvailableAddons
  private

  # The addons a menu or a frame may link to: available ones, and none at all without a configured
  # source, where Source.current would raise and Registry log it on every open.
  def available_addons
    Maker::Addons::Source.configured? ? Maker::Addons::Registry.all.select(&:available?) : []
  end
end
