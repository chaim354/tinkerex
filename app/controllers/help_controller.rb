# /help: what the library is, what a Projects/ folder becomes, why a tool can be missing, and how
# accounts work. Signed-in only, like every page here. Copy that differs per backend asks
# `capabilities`, never an adapter class or LIBRARY_BACKEND.
class HelpController < ApplicationController
  # Reachable before the library folder is confirmed: the first-run screen links here, and an
  # explanation must not bounce back to the question it explains.
  skip_before_action :require_library_folder!

  def show; end
end
